module riscv #( parameter PROGRAM_FILE = "tb/hex/program1.hex")(
    input logic clk,
    input logic reset
);
    
    typedef struct packed {
        logic [31:0] pc;
        logic [31:0] pc_4;
        logic [31:0] instr;
    } if_id_t;

    typedef struct packed {
        logic [31:0] pc_4;
        logic [2:0]  funct3;
        logic [31:0] regA;
        logic [31:0] rd2;
        logic [31:0] imm;
        logic [31:0] pc_imm;
        logic [4:0] rd,rs1,rs2;
        logic we,mem_write,mem_read,alu_src;
        logic [1:0] jump;
        logic [3:0] alu_op;
        logic [2:0] write_back;
    } id_ex_t;

    typedef struct packed {
        logic [31:0] pc_4;
        logic [31:0] pc_imm;
        logic [31:0] imm;
        logic [31:0] result;
        logic [2:0] funct3;
        logic [4:0] rd;
        logic [31:0] rd2;
        logic we,mem_write,mem_read;
        logic [2:0] write_back;
    } ex_mem_t;

    typedef struct packed {
        logic [31:0] pc_4;
        logic [31:0] pc_imm;
        logic [31:0] imm;
        logic [31:0] result;
        logic [4:0] rd;
        logic we;
        logic [2:0] write_back;
        logic [31:0] read_data;
    } mem_wb_t; 

    if_id_t if_id;
    id_ex_t id_ex;
    ex_mem_t ex_mem;
    mem_wb_t mem_wb;
    
    // Outputs of Control Unit
    logic we;
    logic mem_write;
    logic mem_read;
    logic [1:0] jump;
    logic [3:0] alu_op;
    logic alu_src;
    logic [2:0] write_back;
    
    // Input and Output Program Counter
    logic [31:0] pc_next;
    logic [31:0] pc; 
    
    logic [31:0] instr; // Instruction Memory
    
    // Inputs and Outputs of Registers module
    logic [4:0]  rd, rs1, rs2; 
    logic [31:0] wd;
    logic [31:0] rd1,rd2;
    
    // Inputs and Outputs of alu module
    logic [31:0] regA, regB, result;
    logic zero;

    // Inputs and Output of RAM module
    logic [31:0] read_data;

    // Imm generator module
    logic [31:0] imm;

    logic [31:0] pc_4, pc_imm;
    logic [2:0] funct3;

    logic [1:0] foward_aluA, foward_aluB;
    logic stall;

    logic [31:0] aux;
    logic [31:0] ex_mem_fwd;

    logic jump_taken;
    logic [31:0] jump_target;

    assign pc_4 = pc + 4;
    assign pc_next = jump_taken ? jump_target : pc_4;
    program_counter program_counter(clk, reset, stall, pc_next, pc);
    instr_mem #(.PROGRAM_FILE(PROGRAM_FILE)) instr_mem(pc,instr);

    assign rd = if_id.instr[11:7];
    assign funct3 = if_id.instr[14:12];
    assign rs1 = if_id.instr[19:15];
    assign rs2 = if_id.instr[24:20];
    regfile regfile(clk, reset, mem_wb.we, rs1, rs2, mem_wb.rd, wd, rd1, rd2);
    control_unit control(if_id.instr[6:0],funct3,if_id.instr[30], we, mem_write,mem_read, jump, alu_op,alu_src, write_back);
    imm_generator imm_generator(if_id.instr,imm);
    assign pc_imm = if_id.pc + imm;

    hazard_unit hazard_unit(
        .rs1_id      (rs1),
        .rs2_id      (rs2),
        .mem_read_ex (id_ex.mem_read),
        .rd_ex       (id_ex.rd),
        .stall       (stall),

        .rs1_ex      (id_ex.rs1),
        .rs2_ex      (id_ex.rs2),
        .we_mem      (ex_mem.we),
        .rd_mem      (ex_mem.rd),
        
        .rd_wb       (mem_wb.rd),
        .we_wb       (mem_wb.we),
        
        .foward_aluA (foward_aluA),
        .foward_aluB (foward_aluB)
    );
    
    mux5 ExMemFwd(ex_mem.result, 32'd0, ex_mem.pc_4, ex_mem.pc_imm, ex_mem.imm, ex_mem.write_back, ex_mem_fwd);
    mux3 ForwardA(id_ex.regA,ex_mem_fwd,wd,foward_aluA,regA);
    mux3 ForwardB(id_ex.rd2,ex_mem_fwd,wd,foward_aluB,aux);
    mux2 AluSrc(aux, id_ex.imm, id_ex.alu_src, regB);
    alu alu(regA,regB,id_ex.alu_op,result,zero);
    jump_module jump_module(id_ex.jump,zero,id_ex.funct3,id_ex.pc_4,id_ex.pc_imm,result,jump_taken, jump_target);
    
    data_mem #(.PROGRAM_FILE(PROGRAM_FILE)) data_mem(clk,ex_mem.mem_write,ex_mem.mem_read,ex_mem.funct3,ex_mem.result,ex_mem.rd2,read_data);
    
    mux5 WriteBack(mem_wb.result,mem_wb.read_data,mem_wb.pc_4,mem_wb.pc_imm,mem_wb.imm,mem_wb.write_back,wd); 

    //if_id
    always_ff @(posedge clk) begin
        if (reset || jump_taken) if_id <= '0;
        else if (!stall) begin
            if_id.pc    <= pc;
            if_id.pc_4  <= pc_4;
            if_id.instr <= instr;
        end
    end

    //id_ex
    always_ff @(posedge clk) begin
        if (reset || jump_taken || stall) id_ex <= '0;
        else begin
            id_ex.pc_4       <= if_id.pc_4;

            id_ex.funct3     <= funct3;
            id_ex.regA       <= rd1;
            id_ex.rd2        <= rd2;
            id_ex.imm        <= imm;
            id_ex.pc_imm     <= pc_imm;
            id_ex.rd         <= rd;
            id_ex.we         <= we;
            id_ex.mem_write  <= mem_write;
            id_ex.mem_read   <= mem_read;
            id_ex.alu_src    <= alu_src;
            id_ex.jump       <= jump;
            id_ex.alu_op     <= alu_op;
            id_ex.write_back <= write_back;
            id_ex.rs1        <= rs1;
            id_ex.rs2        <= rs2;   
        end
    end

    always_ff @(posedge clk) begin
        if (reset) ex_mem <= '0;
        else begin
            ex_mem.pc_4       <= id_ex.pc_4;
            ex_mem.pc_imm     <= id_ex.pc_imm;
            ex_mem.imm        <= id_ex.imm;
            ex_mem.funct3     <= id_ex.funct3;
            ex_mem.rd2        <= aux;
            ex_mem.rd         <= id_ex.rd;
            ex_mem.we         <= id_ex.we;
            ex_mem.mem_write  <= id_ex.mem_write;
            ex_mem.mem_read   <= id_ex.mem_read;
            ex_mem.write_back <= id_ex.write_back;

            ex_mem.result     <= result;
        end
    end

    always_ff @(posedge clk) begin
        if (reset) mem_wb <= '0;
        else begin
            mem_wb.pc_4       <= ex_mem.pc_4;
            mem_wb.pc_imm     <= ex_mem.pc_imm;
            mem_wb.imm        <= ex_mem.imm;
            mem_wb.result     <= ex_mem.result;
            mem_wb.rd         <= ex_mem.rd;
            mem_wb.we         <= ex_mem.we;
            mem_wb.write_back <= ex_mem.write_back;

            mem_wb.read_data  <= read_data;
        end
    end

endmodule