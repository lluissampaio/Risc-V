module hazard_unit (
    //stage 2(ID)- Stall (load-use)
    input  logic [4:0] rs1_id, rs2_id,
    input  logic       mem_read_ex,
    input  logic [4:0] rd_ex,
    output logic       stall,

    //stage 3(EX)- Forwarding(Mem->Ex)
    input  logic [4:0] rs1_ex, rs2_ex,
    input  logic       we_mem,
    input  logic [4:0] rd_mem,
    
    //stage 3(EX)- Forwarding(WB->Ex)
    input  logic [4:0] rd_wb,
    input  logic       we_wb,
    
    output logic [1:0] foward_aluA, foward_aluB
);

    //stage 2- detecting use after load
    always_comb begin
        stall = 1'b0;
        if (mem_read_ex && rd_ex != 5'd0 && (rd_ex == rs1_id || rd_ex == rs2_id)) begin
            stall = 1'b1;
        end
    end

    //stage 3- fowarding alu_result from last cycle or wb from wb stage to alu operand 
    always_comb begin
        foward_aluA = 2'b00;
        foward_aluB = 2'b00;
        if (we_mem && rd_mem != 5'd0 && rd_mem == rs1_ex) begin
            foward_aluA = 2'b01;
        end
        else if (we_wb && rd_wb != 5'd0 && rd_wb == rs1_ex) begin
            foward_aluA = 2'b10;
        end
        if (we_mem && rd_mem != 5'd0 && rd_mem == rs2_ex) begin
            foward_aluB = 2'b01;
        end
        else if (we_wb && rd_wb != 5'd0 && rd_wb == rs2_ex) begin
            foward_aluB = 2'b10;
        end
    end

endmodule