# 5-Stage Pipelined RV32I Processor in SystemVerilog

**Technical Report**

| | |
|---|---|
| **Author** | Luís Sampaio |
| **Language** | SystemVerilog (IEEE 1800-2012) |
| **Architecture** | 5-Stage Pipelined RV32I (`IF`, `ID`, `EX`, `MEM`, `WB`) |
| **Date** | December 2026 |

---

## 1. Introduction

This report describes the design, implementation, and verification of a **5-stage pipelined processor** implementing the RISC-V **RV32I** base integer instruction set in SystemVerilog. The design is modular and structural: each hardware block (ALU, register file, memories, control unit, immediate generator, multiplexers, program counter, jump logic, and hazard unit) is implemented as an independent module, and a top-level module ([`riscv.sv`](rtl/riscv.sv)) connects them across five pipeline stages separated by pipeline registers.

Since the moment I took the FSC course, I have always had a strong desire to implement a RISC-V processor. However, two years ago, I knew almost nothing about the subject and did not even know what SystemVerilog was. As I became more interested in hardware description languages, I realized I wanted to build my own RISC-V processor, and I did it!

The project started as a single-cycle RV32I processor (archived in the `single-cycle` branch) and was then evolved into a classic 5-stage pipeline (`IF`, `ID`, `EX`, `MEM`, `WB`) with full data forwarding, load-use stall detection, register file internal bypass, and branch/jump flushing. It supports all 37 arithmetic, logic, shift, comparison, load, store, branch, jump, and upper-immediate instructions of the RV32I reference card, and passes all 38 official `rv32ui` compliance tests.

## 2. Objectives

- Understand how RV32I instructions are fetched, decoded, executed, and retired across a 5-stage pipeline.
- Practice synthesizable and behavioral SystemVerilog constructs: `always_ff`, `always_comb`, `typedef struct packed`, parameters, `case` statements, signed/unsigned arithmetic, byte-addressable memory arrays, and structural modeling.
- Design and verify hardware solutions for pipeline hazards: data forwarding (`MEM -> EX`, `WB -> EX`), register file write-first bypass, load-use stalling, and control-flow flushing.
- Verify individual hardware blocks with unit testbenches and validate the complete processor against custom programs and the official `riscv-tests` (`rv32ui`) suite.
- Maintain a clean pipelined baseline on `main` to build future extensions on top of (such as RV32M multiplication/division).

## 3. Supported Instructions

The reference for the instruction set is the *RISC-V Reference Card* from the FSC course (December 2024).

| Type | Opcode | Instructions |
|---|---|---|
| R | `0110011` | `add` `sub` `and` `or` `xor` `sll` `srl` `sra` `slt` `sltu` |
| I (ALU) | `0010011` | `addi` `andi` `ori` `xori` `slli` `srli` `srai` `slti` `sltiu` |
| I (load) | `0000011` | `lb` `lh` `lw` `lbu` `lhu` |
| S | `0100011` | `sb` `sh` `sw` |
| B | `1100011` | `beq` `bne` `blt` `bge` `bltu` `bgeu` |
| J | `1101111` | `jal` |
| I (jump) | `1100111` | `jalr` |
| U | `0110111` | `lui` |
| U | `0010111` | `auipc` |

**Total: 37 distinct instructions.**

**Not supported in this version:**

- M extension (integer multiplication and division)
- `fence`, `ecall`, `ebreak`, and CSR instructions (treated safely as `nop` because the control unit deasserts all write enables on unknown opcodes)
- Compressed instructions (C extension)
- Misaligned word/half-word memory accesses (accesses are assumed naturally aligned)
- Exceptions and interrupts

## 4. Architecture Overview

Execution is split into **five pipeline stages** so that up to five instructions overlap in flight at the same time:

1. **IF (Instruction Fetch):** `program_counter` holds the current `pc`, `instr_mem` reads `instr`, and a combinational adder computes `pc_4 = pc + 4`. Next-PC selection (`pc_next = jump_taken ? jump_target : pc_4`) happens directly in this stage.
2. **ID (Instruction Decode):** `control_unit` decodes `if_id.instr`, `regfile` reads `rs1`/`rs2`, `imm_generator` builds `imm`, and an adder computes `pc_imm = if_id.pc + imm`. Load-use hazards are detected here against the instruction currently in `EX`.
3. **EX (Execute):** `ForwardA` and `ForwardB` (`mux3`) resolve data dependencies before `AluSrc` (`mux2`) selects between the forwarded `rd2` (`aux`) and `imm`. `alu` computes `result` and `zero`, and `jump_module` evaluates branches and jumps (`jump_taken`, `jump_target`).
4. **MEM (Memory Access):** `data_mem` performs synchronous stores (`sb`, `sh`, `sw`) and combinational loads (`lb`, `lh`, `lw`, `lbu`, `lhu`). `ExMemFwd` (`mux5`) selects the true write-back value of the instruction in `ex_mem` (`result`, `pc_4`, `pc_imm`, or `imm`) for forwarding to `EX`.
5. **WB (Write-Back):** `WriteBack` (`mux5`) selects the final value `wd` written back to `regfile` at address `mem_wb.rd` when `mem_wb.we` is asserted.

```text
   IF          |       ID          |           EX            |      MEM       |    WB
               |                   |                         |                |
+----+  +----+ | +--------------+  | +-------+  +----+       | +----------+   | +------+
| PC |->|IMEM|-|->| control_unit |-|->|FwdA/B|->|ALU |-------|-| data_mem |---|-| mux5 |
+----+  +----+ | | regfile      |  | |mux3  |  +----+       | +----------+   | | (WB) |
  ^            | | imm_gen      |  | |AluSrc|  |jump_module | | ExMemFwd     | +--+---+
  |            | +--------------+  | +-------+  +-----+------+ | (mux5)       |    |
  |            IF/ID             ID/EX                |      EX/MEM        MEM/WB  |
  +----------------- jump_taken / jump_target --------+                            |
               ^  (flush IF/ID & ID/EX)               ^                            |
               +------ hazard_unit (stall / fwd) -----+-------- wd (to regfile) ---+
```

**Main design choices:**

- **Harvard Architecture with Von Neumann Memory Image Compatibility:** At the hardware level, the processor operates as a **Harvard architecture** with physically separate instruction memory ([`instr_mem.sv`](rtl/modules/instr_mem.sv)) and data memory ([`data_mem.sv`](rtl/modules/data_mem.sv)), enabling simultaneous instruction fetch and data access within a single clock cycle. At the same time, because both memories can initialize from the same unified `PROGRAM_FILE` image (containing both `.text` instructions and `.data` constants), the core seamlessly supports programs compiled for a **Von Neumann (unified memory)** memory map, such as the official `riscv-tests` suite.
- **Separation of control and datapath:** [`control_unit.sv`](rtl/modules/control_unit.sv) decodes the instruction fields and generates control signals, while datapath modules only route and compute data.
- **Dedicated PC adders:** In addition to the main ALU, two combinational adders compute `pc_4 = pc + 4` and `pc_imm = pc + imm`.
  - `pc_4` is reused as the link address written back to `rd` by `jal` and `jalr`.
  - `pc_imm` is reused both as the branch/jump target and as the value written back to `rd` by `auipc`.
- **ALU reuse for branch evaluation:** Conditional branches (`B-type`) use the main ALU (`SUB`, `SLT`, or `SLTU`) together with `funct3` and the ALU `zero` flag inside [`jump_module.sv`](rtl/modules/jump_module.sv) to resolve all six branch conditions without extra comparator hardware.
- The main architectural decisions are explained in `Sections 4.3, 5.8, 5.9, and 5.11`, where the pipeline trade-offs, next-PC logic, hazard unit, and top-level integration are described in detail.

### 4.1 Pipeline Registers

Instead of creating separate wrapper modules with dozens of ports for each stage boundary, the four pipeline registers are defined in [`rtl/riscv.sv`](rtl/riscv.sv) as `typedef struct packed` types (`if_id_t`, `id_ex_t`, `ex_mem_t`, `mem_wb_t`) and updated in four `always_ff @(posedge clk)` blocks:

| Register | Fields Stored | Reset / Flush / Stall Behavior |
|---|---|---|
| `if_id` | `pc`, `pc_4`, `instr` | Cleared on `reset \|\| jump_taken`; holds value when `stall == 1` |
| `id_ex` | `pc_4`, `funct3`, `regA`, `rd2`, `imm`, `pc_imm`, `rd`, `rs1`, `rs2`, `we`, `mem_write`, `mem_read`, `alu_src`, `jump`, `alu_op`, `write_back` | Cleared on `reset \|\| jump_taken \|\| stall` (injects NOP bubble) |
| `ex_mem` | `pc_4`, `pc_imm`, `imm`, `funct3`, `rd`, `rd2` (from `aux`), `we`, `mem_write`, `mem_read`, `write_back`, `result` | Cleared on `reset` |
| `mem_wb` | `pc_4`, `pc_imm`, `imm`, `result`, `rd`, `we`, `write_back`, `read_data` | Cleared on `reset` |

Because `rd` travels through all four registers, the `regfile` write port always receives the destination register of the instruction currently in `WB` (`mem_wb.rd`), never the one being decoded in `ID`.

### 4.2 Hazard Handling

- **Data Forwarding (`MEM -> EX` and `WB -> EX`):** In Stage 3 (`EX`), `hazard_unit` compares `id_ex.rs1` and `id_ex.rs2` against `ex_mem.rd` (priority 1, `2'b01`) and `mem_wb.rd` (priority 2, `2'b10`), checking `we` and `rd != x0`.
  - Forwarding from `ex_mem` goes through `ExMemFwd` (`mux5`) so instructions whose result is not in `ex_mem.result` (`lui` -> `imm`, `auipc` -> `pc_imm`, `jal`/`jalr` -> `pc_4`) forward the right value with zero stall cycles.
  - Forwarding from `mem_wb` uses `wd` (the output of `WriteBack`), which already holds the final value for every instruction including loads.
  - `ForwardB` is placed **before** `AluSrc` (`mux2`) so immediate instructions (`addi`, `lw`) do not have their immediate overwritten, and its output (`aux`) is also latched into `ex_mem.rd2` so store instructions (`sb`, `sh`, `sw`) write forwarded data to memory.
- **Register File Internal Bypass (3-Instruction Distance):** When an instruction in `WB` writes to the same register that an instruction in `ID` is reading in the same cycle, [`regfile.sv`](rtl/modules/regfile.sv) forwards `wd` directly to `rd1`/`rd2` (write-first).
- **Load-Use Stall:** Loads (`lb`, `lh`, `lw`, `lbu`, `lhu`) only produce their data in Stage 4 (`MEM`). When `id_ex.mem_read == 1` and `id_ex.rd != 0` matches `rs1` or `rs2` in `ID`, `hazard_unit` asserts `stall = 1`. On the next clock edge, `PC` and `if_id` freeze (keeping the dependent instruction in `ID` and the following instruction waiting in `IF`) while `id_ex` is cleared to `'0` (inserting a 1-cycle bubble). In the following cycle, the load moves to `mem_wb` and the bubble moves to `ex_mem`, so the normal `WB -> EX` forwarding path delivers `wd` to the dependent instruction without needing to propagate `stall` through the pipeline registers.
- **Control Hazards (Branch/Jump Flush):** The processor assumes branches are not taken and fetches sequentially (`pc + 4`). Branches and jumps are resolved in Stage 3 (`EX`) by `jump_module`. When `jump_taken == 1`, `PC` loads `jump_target` and both `if_id` and `id_ex` are flushed to `'0`, discarding the two speculatively fetched instructions.

### 4.3 Pipeline Design Decisions & Alternatives Considered

While evolving the single-cycle core into a 5-stage pipeline, several architectural alternatives were considered and explicitly discarded:

- **5-stage pipeline vs. multi-cycle / 4-stage:** A multi-cycle FSM would reuse hardware (one ALU, one memory) but still execute one instruction at a time (3–5 CPI). A 4-stage pipeline would merge two stages at the cost of a longer critical path. The classic 5-stage pipeline (`IF`, `ID`, `EX`, `MEM`, `WB`) reuses almost all existing single-cycle datapath modules directly while targeting ~1 CPI.
- **Packed structs in `riscv.sv` vs. separate stage/register modules:** Wrapping each stage (`stage_if`, `stage_id`, ...) or each pipeline register into standalone modules would have introduced large port lists with 15–20+ signals per boundary—especially once `hazard_unit` needed visibility across `ID`, `EX`, `MEM`, and `WB`. Defining `if_id`, `id_ex`, `ex_mem`, and `mem_wb` as `typedef struct packed` inside `riscv.sv` kept the top-level concise while isolating hazard logic in [`hazard_unit.sv`](rtl/modules/hazard_unit.sv) and [`mux3.sv`](rtl/modules/mux3.sv).
- **Not propagating `stall` into the forwarding unit:** Initially, I thought `stall` would need to be stored in `if_id` and `id_ex` so the forwarding logic in `EX` would know a load-use stall had just happened and read from `WB`. Because `hazard_unit` is purely combinational and only inspects the current pipeline snapshot, this turned out to be unnecessary: once the stall freezes `PC`/`if_id`, injects a NOP bubble (`we = 0`) into `ex_mem`, and advances the load into `mem_wb`, the pipeline state is identical to having a manual `nop` in code, and normal `WB -> EX` forwarding (`wd`) delivers the loaded value automatically.
- **Resolving branches in `EX` instead of `MEM`:** Keeping `jump_module` in `EX` avoids carrying `jump` and `zero` into `ex_mem` and reduces the branch flush penalty from 3 instructions down to 2 (`if_id` and `id_ex`).
- **Reusing `mux5` (`ExMemFwd`) instead of restructuring `WriteBack`:** An alternative to `ExMemFwd` would be selecting between `result`, `pc_4`, `pc_imm`, and `imm` at the end of `EX` before latching `ex_mem.result` (shrinking `WriteBack` to a `mux2`). Because `mux5` was already implemented and verified, instantiating `ExMemFwd` resolved `lui`/`auipc`/`jal` forwarding from `ex_mem` without changing the existing write-back datapath.
- **Keeping combinational memory reads:** Both `instr_mem` and `data_mem` still use combinational reads (which synthesize to LUTRAM rather than FPGA BRAM) to keep the initial pipeline transition clean; converting them to synchronous BRAM reads is left as a dedicated next step.

## 5. Module Description

### 5.1 `program_counter` ([`rtl/modules/program_counter.sv`](rtl/modules/program_counter.sv))

A 32-bit register with synchronous active-high `reset` and a `stall` input. On each rising clock edge, it resets `pc` to `0` if `reset` is high, holds its current value if `stall` is high, and latches `pc_next` otherwise. Instruction memory is indexed using `pc[31:2]`.

### 5.2 `instr_mem` ([`rtl/modules/instr_mem.sv`](rtl/modules/instr_mem.sv))

A 4096-word (16 KB) read-only instruction memory initialized at simulation start from a hexadecimal file via `$readmemh(PROGRAM_FILE, mem)`. Reads are combinational (`instr = mem[addr[31:2]]`).

### 5.3 `control_unit` ([`rtl/modules/control_unit.sv`](rtl/modules/control_unit.sv))

Combinational instruction decoder placed in Stage 2 (`ID`). Inputs are `opcode` (`if_id.instr[6:0]`), `funct3` (`if_id.instr[14:12]`), and bit 30 (`if_id.instr[30]`). The ALU decoder is integrated directly into this unit, outputting a 4-bit `alu_op` rather than using an intermediate 2-bit `ALUOp` signal.

| Output | Width | Meaning |
|---|---|---|
| `reg_write` | 1 | Enables writing `wd` to `rd` in the register file (propagated to `WB`) |
| `mem_write` | 1 | Enables synchronous write to data memory (propagated to `MEM`) |
| `mem_read` | 1 | Enables combinational read from data memory and load-use detection |
| `jump` | 2 | Next-PC mode in `EX`: `00` sequential, `01` B-type branch, `10` `jal`, `11` `jalr` |
| `alu_op` | 4 | Selects the ALU operation (see Section 5.4) |
| `alu_src` | 1 | ALU second operand (`regB`): `0` = forwarded `rd2` (`aux`), `1` = `imm` |
| `write_back` | 3 | Selects data written to `rd`: `000` ALU, `001` memory, `010` `pc+4`, `011` `pc+imm`, `100` `imm` |

Bit 30 (`funct7_5`) is inspected only when required by the RV32I encoding: R-type (`add`/`sub`, `srl`/`sra`) and I-type shift immediates (`srli`/`srai`). For other I-type instructions (such as `addi`), bit 30 is part of the 12-bit immediate and is ignored by the decoder.

### 5.4 `alu` ([`rtl/modules/alu.sv`](rtl/modules/alu.sv))

32-bit combinational Arithmetic and Logic Unit in Stage 3 (`EX`). Receives `regA`, `regB`, and `alu_op`, and outputs `res` and `zero_flag` (`1` when `res == 0`).

| `alu_op` | Operation | Description |
|---|---|---|
| `0000` | `ADD` | `regA + regB` |
| `0001` | `SUB` | `regA - regB` |
| `0010` | `AND` | `regA & regB` |
| `0011` | `OR` | `regA \| regB` |
| `0100` | `XOR` | `regA ^ regB` |
| `0101` | `SLL` | Logical left shift by `regB[4:0]` |
| `0110` | `SRL` | Logical right shift by `regB[4:0]` |
| `0111` | `SRA` | Arithmetic right shift (`$signed(regA) >>> regB[4:0]`) |
| `1000` | `SLT` | Signed set less than (`$signed(regA) < $signed(regB)`) |
| `1001` | `SLTU` | Unsigned set less than (`regA < regB`) |

### 5.5 `regfile` ([`rtl/modules/regfile.sv`](rtl/modules/regfile.sv))

32 general-purpose 32-bit registers (`x0`–`x31`) with two asynchronous read ports (`rs1`, `rs2` in `ID`), one synchronous write port (`rd`, `wd`, `we` from `WB`), and synchronous reset. Register `x0` is hardwired to `0`: reads from address `0` always return `32'd0` and writes to `rd == 0` are ignored. To handle read-after-write hazards across 3 instructions (when `WB` writes to the same register that `ID` reads in the same cycle), the read logic implements a **write-first bypass**: if `we && rs1 == rd` (with `rs1 != 0`), `rd1` directly returns `wd` (and the same for `rs2`/`rd2`).

### 5.6 `data_mem` ([`rtl/modules/data_mem.sv`](rtl/modules/data_mem.sv))

A 4096-word (16 KB) byte-addressable RAM in Stage 4 (`MEM`). Reads are combinational (gated by `mem_read`) and writes are synchronous on `posedge clk` (gated by `mem_write`). When `PROGRAM_FILE` is specified, `data_mem` also initializes from `$readmemh(PROGRAM_FILE, mem)` so pre-populated `.data` sections in unified Von Neumann binaries are immediately accessible to load/store instructions. `funct3` determines the access width and sign/zero extension:

| `funct3` | Load | Store | Behavior |
|---|---|---|---|
| `000` | `lb` | `sb` | Byte access; loads are sign-extended to 32 bits |
| `001` | `lh` | `sh` | Half-word access; loads are sign-extended to 32 bits |
| `010` | `lw` | `sw` | 32-bit word access |
| `100` | `lbu` | — | Byte load, zero-extended to 32 bits |
| `101` | `lhu` | — | Half-word load, zero-extended to 32 bits |

The byte offset `addr[1:0]` selects the target byte or half-word within `mem[addr[31:2]]`. Partial stores (`sb`, `sh`) update only the targeted bytes while preserving the rest of the 32-bit word.

### 5.7 `imm_generator` ([`rtl/modules/imm_generator.sv`](rtl/modules/imm_generator.sv))

Extracts and sign-extends the 32-bit immediate value from `if_id.instr[31:7]` in Stage 2 (`ID`):

| Format | Opcodes | Immediate Construction |
|---|---|---|
| I | `0010011`, `0000011`, `1100111` | `{{20{instr[31]}}, instr[31:20]}` |
| S | `0100011` | `{{20{instr[31]}}, instr[31:25], instr[11:7]}` |
| B | `1100011` | `{{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0}` |
| U | `0110111`, `0010111` | `{instr[31:12], 12'b0}` |
| J | `1101111` | `{{12{instr[31]}}, instr[19:12], instr[20], instr[30:21], 1'b0}` |

### 5.8 `jump_module` ([`rtl/modules/jump_module.sv`](rtl/modules/jump_module.sv))

Evaluates control-flow instructions in Stage 3 (`EX`) using `id_ex.jump`, `zero`, `id_ex.funct3`, `id_ex.pc_4`, `id_ex.pc_imm`, and `alu_result`, producing `pc_next` (`jump_target`) and a 1-bit `jump_taken` flag (`pc_4 != pc_next`):

- **`2'b00` (Sequential):** `pc_next = pc_4` (`jump_taken = 0`).
- **`2'b01` (B-Type Branch):** Selects `pc_imm` (taken) or `pc_4` (not taken) depending on `funct3` and `flag_zero`.
- **`2'b10` (`jal`):** `pc_next = pc_imm`.
- **`2'b11` (`jalr`):** `pc_next = {alu_result[31:1], 1'b0}` (unconditional register-relative jump with the least significant bit cleared, as required by the RV32I specification).

| Branch Instruction | `funct3` | ALU Operation | Branch Taken Condition (`pc_next = pc_imm`) |
|---|---|---|---|
| `beq` | `000` | `SUB` | `flag_zero == 1` (`rs1 == rs2`) |
| `bne` | `001` | `SUB` | `flag_zero == 0` (`rs1 != rs2`) |
| `blt` | `100` | `SLT` | `flag_zero == 0` (ALU result is `1`, meaning `rs1 < rs2` signed) |
| `bge` | `101` | `SLT` | `flag_zero == 1` (ALU result is `0`, meaning `rs1 >= rs2` signed) |
| `bltu` | `110` | `SLTU` | `flag_zero == 0` (ALU result is `1`, meaning `rs1 < rs2` unsigned) |
| `bgeu` | `111` | `SLTU` | `flag_zero == 1` (ALU result is `0`, meaning `rs1 >= rs2` unsigned) |

One of the key design decisions in this project was the definition of the next-PC logic. Initially, the reference diagram suggested a simple branch structure that was only sufficient for a limited case, such as `beq`, and could not naturally support the full set of RV32I control-flow instructions, including jumps and the remaining branch conditions. Because the ALU performs only one operation per instruction, the control-flow decision could not be handled by a single `mux2` based on a single comparison.

I therefore decided that the next-PC signal needed a more capable selection scheme, where the jump logic could choose among three distinct targets—`pc + 4`, `pc + imm`, and the `ALU result`—depending on the instruction type and the ALU output. Moving this selection into [`jump_module.sv`](rtl/modules/jump_module.sv) eliminated the external `PCSrc` 2-to-1 multiplexer from the single-cycle stage. When moving to the 5-stage pipeline, `jump_module` was extended with the `jump_taken` output alongside `jump_target`: instead of feeding `id_ex.pc_4` back to the PC on normal instructions (which would point two instructions behind), Stage 1 (`IF`) selects `pc_next = jump_taken ? jump_target : pc_4`, and `jump_taken` also flushes `if_id` and `id_ex`.

### 5.9 `hazard_unit` ([`rtl/modules/hazard_unit.sv`](rtl/modules/hazard_unit.sv))

Combinational unit using a `<signal>_<stage>` naming convention, divided into two blocks:

- **Stage 2 (`ID`) — Load-Use Stall Detection:** Compares `rs1_id` and `rs2_id` against `rd_ex` when `mem_read_ex` is asserted (`rd_ex != 0`). Asserts `stall = 1` on a match.
- **Stage 3 (`EX`) — Data Forwarding (`foward_aluA`, `foward_aluB`):** 2-bit selectors for `ForwardA` and `ForwardB`:
  - `2'b00`: no forwarding (use `id_ex.regA` / `id_ex.rd2`)
  - `2'b01`: forward from `ex_mem` (`ex_mem_fwd`) — highest priority when `we_mem && rd_mem != 0 && rd_mem == rs_ex`
  - `2'b10`: forward from `mem_wb` (`wd`) — used when `we_wb && rd_wb != 0 && rd_wb == rs_ex` and `ex_mem` did not match

### 5.10 `mux3` ([`rtl/modules/mux3.sv`](rtl/modules/mux3.sv))

32-bit 3-to-1 combinational multiplexer used in Stage 3 (`EX`) for `ForwardA` and `ForwardB`, selecting between the register file operand (`2'b00`), `ex_mem_fwd` (`2'b01`), and `wd` (`2'b10`).

### 5.11 `riscv` Top-Level ([`rtl/riscv.sv`](rtl/riscv.sv))

The top-level module instantiates all the modules above and interconnects them across the five pipeline stages. I initially followed the reference diagram provided by the professor, which used simple 2-to-1 multiplexers (`PCSrc` and `MemtoReg`) designed around a basic subset of instructions (`add`, `sub`, `lw`, `sw`, `beq`). Supporting the complete RV32I instruction set required two structural upgrades: replacing `PCSrc` with [`jump_module.sv`](rtl/modules/jump_module.sv), and extending `MemtoReg` into a **5-input Write-Back Multiplexer ([`mux5.sv`](rtl/modules/mux5.sv))** so the register file can receive data from the `ALU`, `memory`, `pc + 4`, `pc + imm`, or an `immediate value`.

On top of that datapath, `riscv.sv` defines the four packed-struct pipeline registers (`if_id`, `id_ex`, `ex_mem`, `mem_wb`) and wires the hazard-handling paths (`hazard_unit`, `ExMemFwd`, `ForwardA`, `ForwardB`, `stall`, and `jump_taken` flush). Keeping the external interface unchanged (`clk` and `reset`) allowed reusing the existing test infrastructure directly.

## 6. Verification and Testing

### 6.1 Methodology

Verification was conducted at two levels using **Icarus Verilog 12.0** (`-g2012`):

1. **Unit-Level Verification (`tb/modules/*_tb.sv`):** Each core hardware module was verified in isolation with self-checking testbenches (`control_unit_tb.sv` alone runs 86 assertions covering all 37 RV32I instructions plus invalid/`nop` opcodes).
2. **System-Level Verification ([`tb/riscv_tb.sv`](tb/riscv_tb.sv)):** Loads a `.hex` program via `PROGRAM_FILE`, asserts synchronous `reset` for two cycles, and runs until a halt condition (`ecall`, `ebreak`, uninitialized instruction memory, or self-loop `pc_next == pc`), bounded by `MAX_CYCLES`. For the 5-stage pipeline, the testbench:
   - Ignores speculative fetches in `IF` when `dut.jump_taken == 1'b1`.
   - Captures `halt_pc` and `halt_instr` at the halt point and runs **4 extra drain cycles** so instructions in `ID`, `EX`, `MEM`, and `WB` finish writing back before checking registers and memory.
   - Explicitly fails `rv32ui` tests if the core halts without reaching `ecall` (`0x00000073`), preventing false passes.

### 6.2 System Test Programs

#### 1. [`tb/hex/program1.hex`](tb/hex/program1.hex) (24 instructions, 28 cycles) — ALU & Data Memory
Tests R-type and I-type arithmetic, bitwise logic, logical/arithmetic shifts (`slli`, `srli`, `srai`), signed/unsigned comparisons (`slt`, `sltu`), word/half-word/byte stores (`sw`, `sh`, `sb`), and sign/zero-extended loads (`lw`, `lh`, `lhu`, `lb`, `lbu`).

Final register and memory state:

| Register | Value | Register | Value | Register | Value |
|---|---|---|---|---|---|
| `x1` | `0000000A` | `x8` | `FFFFFFFF` | `x15` | `FFFFFFFF` |
| `x2` | `00000014` | `x9` | `000000A0` | `x16` | `000000FF` |
| `x3` | `0000001E` | `x10` | `0000000F` | `x17` | `00A0140A` |
| `x4` | `0000000A` | `x11` | `FFFFFFFF` | `x18` | `000000A0` |
| `x5` | `00000000` | `x12` | `00000001` | `x0` | `00000000` |
| `x6` | `0000001E` | `x13` | `00000000` | `PC` | `00000060` |
| `x7` | `0000001E` | `x14` | `0000001E` | | |

Data memory: `mem[0] = 0000001E`, `mem[1] = FFFFFFFF`, `mem[2] = 00A0140A`.

#### 2. [`tb/hex/program2.hex`](tb/hex/program2.hex) (15 instructions) — Conditional Branch & Loop
Tests forward and backward `beq` branches (taken and not taken) and a bounded loop counter (`x8` incrementing up to `x9 = 3`), writing `42` (`0x2A`) to `x10`.

Final state: `x1 = 00000005`, `x2 = 00000005`, `x3 = 00000000`, `x4 = 00000001`, `x5 = 00000007`, `x6 = 00000002`, `x8 = 00000003`, `x9 = 00000003`, `x10 = 0000002A` (with `halt_pc = 0000003C` instead of `00000038` due to the speculative fetch after the final self-loop before it resolves in `EX`).

#### 3. [`tb/hex/program3.hex`](tb/hex/program3.hex) (26 instructions) — Full Control Flow & Upper Immediates
Covers all 6 conditional branches (`beq`, `bne`, `blt`, `bge`, `bltu`, `bgeu` — both taken and not taken, signed and unsigned), `jal`, `jalr`, `lui`, and `auipc`. Skipped instructions attempt to write `99` (`0x63`) to `x20`, so any faulty branch or jump is immediately caught if `x20 != 0`.

Final state:

| Register | Value | Meaning |
|---|---|---|
| `x1` | `FFFFFFFF` | `-1` (`0xFFFFFFFF`) used for signed vs. unsigned branch tests |
| `x2` | `00000001` | `+1` |
| `x3` | `00000001` | Reached after `blt`/`bltu` verification |
| `x4` | `00000002` | Reached after `bge`/`bgeu` verification |
| `x5` | `00000048` | Return address (`pc + 4`) saved by `jal` |
| `x6` | `12345000` | Loaded via `lui x6, 0x12345` |
| `x7` | `00001050` | Computed via `auipc x7, 1` (`0x50 + 0x1000`) |
| `x9` | `00000054` | Base PC captured via `auipc x9, 0` |
| `x10` | `0000005C` | Return address (`pc + 4`) saved by `jalr` |
| `x11` | `00000007` | Executed at `jalr` target (`x9 + 12`) |
| `x20` | `00000000` | Error sentinel (`0` confirms no wrong branch/jump occurred) |
| `PC` | `00000068` | Speculatively fetched 1 word past the final infinite loop (`00000064`) |

#### 4. Official `riscv-tests` (`rv32ui`) Suite ([`tb/riscv_tests/`](tb/riscv_tests/)) — 38 Compliance Programs
The pipelined processor was validated against all **38 official `rv32ui` assembly tests** from [`riscv-software-src/riscv-tests`](https://github.com/riscv-software-src/riscv-tests) (`simple`, `add`, `addi`, `and`, `andi`, `auipc`, `beq`, `bge`, `bgeu`, `blt`, `bltu`, `bne`, `jal`, `jalr`, `lb`, `lbu`, `lh`, `lhu`, `lui`, `lw`, `or`, `ori`, `sb`, `sh`, `sw`, `sll`, `slli`, `slt`, `slti`, `sltiu`, `sltu`, `sra`, `srai`, `srl`, `srli`, `sub`, `xor`, `xori`).

Each test is compiled with `riscv64-unknown-elf-gcc` (`-march=rv32i -mabi=ilp32`) using [`tb/riscv_tests/riscv_test.h`](tb/riscv_tests/riscv_test.h) and [`tb/riscv_tests/link.ld`](tb/riscv_tests/link.ld). On completion, `RVTEST_PASS` sets `a0` (`x10`) to `0` and executes `ecall`, while `RVTEST_FAIL` writes `(TESTNUM << 1) | 1` to `a0` before `ecall`.

### 6.3 Results Summary

| Test Suite / Program | Target | Result |
|---|---|---|
| `alu_tb`, `control_unit_tb` (86 checks), `data_mem_tb`, `imm_generator_tb`, `jump_module_tb`, `program_counter_tb`, `regfile_tb` | Unit modules | **PASS** |
| [`tb/hex/program1.hex`](tb/hex/program1.hex) | System (`riscv_tb`) — ALU & Load/Store (28 cycles) | **PASS** |
| [`tb/hex/program2.hex`](tb/hex/program2.hex) | System (`riscv_tb`) — Branches & Loop | **Regs/Mem PASS** (`halt_pc` +4 on `j .`) |
| [`tb/hex/program3.hex`](tb/hex/program3.hex) | System (`riscv_tb`) — All Branches, `jal`, `jalr`, `lui`, `auipc` | **Regs/Mem PASS** (`halt_pc` +4 on `j .`) |
| **Official `riscv-tests` (`rv32ui`)** | System (`riscv_tb`) — **38 / 38 official compliance tests** | **PASS (38/38)** |
| **Simulator** | Icarus Verilog (`iverilog`) 12.0 (`-g2012`) | — |

Selected `rv32ui` cycle counts on the 5-stage pipeline (including pipeline fill/drain, load-use stalls, and branch flushes): `simple` (36), `auipc` (55), `jal` (56), `lui` (62), `jalr` (136), `addi` (251), `lw` (295), `beq` (340), `add` (492), `sw` (551).

### 6.4 Bugs Found and Fixed During Development

- **Duplicate case labels in branch decoding:** Initially, `bltu` and `bgeu` in `control_unit` and `jump_module` mistakenly repeated the `funct3` encodings of `blt` and `bge` (`100` and `101`) instead of `110` and `111`. Detected with [`program3.hex`](tb/hex/program3.hex).
- **Missing default assignments in `always_comb`:** Inferred latches and unknown (`x`) PC propagation occurred when certain control paths lacked default values. Fixed by initializing all combinational outputs at the top of every `always_comb` block.
- **Clearing the LSB on `jalr` target address:** Per the RV32I specification, `jalr` computes `(rs1 + imm) & ~1` (`{alu_result[31:1], 1'b0}`). Updated in [`jump_module.sv`](rtl/modules/jump_module.sv) and verified with `rv32ui/jalr.S`.
- **0-cycle halt on reset in pipeline:** Initially `jump_module` drove `pc_next` from `id_ex.pc_4` (which is `0` after reset), causing `pc_next == pc` at cycle 0. Fixed by selecting `pc_next = jump_taken ? jump_target : pc_4` directly in Stage 1 (`IF`).
- **False `[PASS]` in `rv32ui` tests before pipeline drain:** Stopping simulation as soon as `ecall` entered `IF` left `sll`/`ori` from `RVTEST_FAIL` still in `EX`/`ID`, so `x10` remained `0`. Fixed in [`tb/riscv_tb.sv`](tb/riscv_tb.sv) by draining 4 cycles before checking `x10`.
- **Forwarding `lui` / `auipc` / `jal` from `ex_mem`:** Sequences like `lui x1, ...` followed immediately by `addi x1, x1, ...` failed when `ForwardA`/`ForwardB` only forwarded `ex_mem.result`. Fixed by adding `ExMemFwd` (`mux5`) to select the real write-back value from `ex_mem`.
- **Store data forwarding:** Store instructions (`sb`, `sh`, `sw`) following an ALU instruction wrote stale register values until `ex_mem.rd2` was updated to latch `aux` (post-`ForwardB`) instead of `id_ex.rd2`.

## 7. How to Build and Run

Using **Icarus Verilog** from the repository root:

```bash
# Run default test program (tb/hex/program1.hex)
iverilog -g2012 -o sim/riscv.out rtl/riscv.sv rtl/modules/*.sv tb/riscv_tb.sv
vvp sim/riscv.out

# Run program2.hex (branch & loop test)
iverilog -g2012 -P riscv_tb.PROGRAM_FILE=\"tb/hex/program2.hex\" -o sim/riscv.out rtl/riscv.sv rtl/modules/*.sv tb/riscv_tb.sv
vvp sim/riscv.out

# Run program3.hex (full control-flow & upper-immediate test)
iverilog -g2012 -P riscv_tb.PROGRAM_FILE=\"tb/hex/program3.hex\" -o sim/riscv.out rtl/riscv.sv rtl/modules/*.sv tb/riscv_tb.sv
vvp sim/riscv.out

# Compile and run all 38 official riscv-tests (rv32ui)
./tb/riscv_tests/run_riscv_tests.sh

# Run a unit testbench (example: control_unit)
iverilog -g2012 -o sim/control_unit.out rtl/modules/control_unit.sv tb/modules/control_unit_tb.sv
vvp sim/control_unit.out
```

## 8. Repository Structure

```text
Risc-V/
├── README.md
├── report.md
├── docs/
│   ├── CPU_RiscV_ReferenceCard_2024.pdf
│   └── RiscV_ReferenceCard_2024.pdf
├── rtl/
│   ├── riscv.sv
│   └── modules/
│       ├── alu.sv
│       ├── control_unit.sv
│       ├── data_mem.sv
│       ├── hazard_unit.sv
│       ├── imm_generator.sv
│       ├── instr_mem.sv
│       ├── jump_module.sv
│       ├── mux2.sv
│       ├── mux3.sv
│       ├── mux5.sv
│       ├── program_counter.sv
│       └── regfile.sv
├── tb/
│   ├── riscv_tb.sv
│   ├── hex/
│   │   ├── program1.hex
│   │   ├── program2.hex
│   │   ├── program3.hex
│   │   └── rv32ui/               # Compiled official riscv-tests (.hex)
│   ├── riscv_tests/
│   │   ├── link.ld
│   │   ├── riscv_test.h
│   │   └── run_riscv_tests.sh
│   └── modules/
│       ├── alu_tb.sv
│       ├── control_unit_tb.sv
│       ├── data_mem_tb.sv
│       ├── imm_generator_tb.sv
│       ├── instr_mem_tb.sv
│       ├── jump_module_tb.sv
│       ├── program_counter_tb.sv
│       └── regfile_tb.sv
└── sim/
```

## 9. Future Work

- **M Extension (`RV32M`):** Add hardware integer multiplication and division on top of the 5-stage pipeline (including multi-cycle stall support if needed).
- **Branch Prediction:** Add a static or 2-bit dynamic branch predictor in `IF` to reduce the 2-cycle flush penalty on taken branches.
- **Synchronous BRAM & FPGA Synthesis:** Convert `instr_mem` and `data_mem` to synchronous reads so FPGA synthesis tools infer real Block RAM instead of LUTRAM, and synthesize the core onto an FPGA board.
- **C Program Execution:** Compile standalone C benchmark programs using `riscv64-unknown-elf-gcc` (`-march=rv32i -mabi=ilp32`) with a startup `crt0.S` and run them on the processor.

## 10. References

1. *RISC-V Reference Card*, FSC L.EIC004, FEUP, December 2024.
2. *The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA*, RISC-V International.
3. D. Patterson and J. Hennessy, *Computer Organization and Design: RISC-V Edition*.

## 11. Usage of AI

AI tools were used as a support mechanism during the development of this project, mainly to accelerate the creation of verification code, refine the structure of the testbenches, and help debug simulation issues. In particular, they were helpful for writing repetitive SystemVerilog test patterns, checking syntax details, and improving the clarity of test descriptions. However, the core logic of the processor design was not delegated to AI: the architectural decisions, the datapath organization, the pipeline stage boundaries, the control-flow strategy, and the hazard handling were based on the course reference card and on the design choices made throughout the project.

The use of AI was therefore limited to small implementation details and auxiliary support, such as debugging wording, validating test structure, and helping to organize the verification flow. The logic itself remained driven by the reference material, by the understanding of the RV32I instruction set, and by the design decisions taken for the processor. In that sense, AI was used as an assistant rather than as the origin of the architectural reasoning.
