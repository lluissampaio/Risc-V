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
        logic [31:0] rd1;
        logic [31:0] rd2;
        logic [31:0] imm;
        logic [31:0] pc_imm;
        logic [4:0] rd;
        logic we,mem_write,mem_read,alu_src;
        logic [1:0] jump;
        logic [3:0] alu_op;
        logic [2:0] write_back;
    } id_ex_t;

    typedef struct packed {
        logic [31:0] result;
        logic [4:0] rd;
        logic we,mem_write,mem_read;
        logic [2:0] write_back;
    } ex_mem_t;

    typedef struct packed {
        logic [4:0] rd;
        logic [31:0] read_data;
        logic we;
        logic [2:0] write_back;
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

    program_counter program_counter(clk,reset,pc_next,pc);
    assign pc_4 = pc + 4;
    instr_mem #(.PROGRAM_FILE(PROGRAM_FILE)) instr_mem(pc,instr);

    regfile regfile(clk, reset, we, instr[19:15], instr[24:20], mem_wb.rd, wd, rd1, rd2);
    assign regA = rd1;
    control_unit control(instr[6:0],instr[14:12],instr[30], we, mem_write,mem_read, jump, alu_op,alu_src, write_back);
    imm_generator imm_generator(instr,imm);
    assign pc_imm = pc + imm;

    mux2 AluSrc(rd2,imm,alu_src,regB); 
    alu alu(regA,regB,alu_op,result,zero);
    jump_module jump_module(jump,zero,instr[14:12],pc_4,pc_imm,result,pc_next);
    
    data_mem #(.PROGRAM_FILE(PROGRAM_FILE)) data_mem(clk,mem_write,mem_read,instr[14:12],result,rd2,read_data);
    
    mux5 WriteBack(result,read_data,pc_4,pc_imm,imm,write_back,wd); 

endmodule