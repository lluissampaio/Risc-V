module hazard_unit (
    input logic we_ex,
    input logic [4:0] rs1_id, rs2_id,
    input logic [4:0] rd_mem,
    output logic foward_aluA, foward_aluB 
);

    always_comb begin
        foward_aluA = 1'b0;
        foward_aluB = 1'b0;
        if (we_ex && rs1_id != 5'd0 && rs1_id == rd_mem) foward_aluA = 1'b1;
        if (we_ex && rs2_id != 5'd0 && rs2_id == rd_mem) foward_aluB = 1'b1;
    end


endmodule