module regfile (
    input  logic        clk,
    input  logic        reset,
    input  logic        we,           // write enable
    input  logic [4:0]  rs1, rs2,     // endereços de leitura
    input  logic [4:0]  rd,           // endereço de escrita
    input  logic [31:0] wd,           // dado a escrever
    output logic [31:0] rd1, rd2      // dados lidos
);   
    logic [31:0] registers [0:31];

    always_comb begin
        if (rs1 == 5'd0) rd1 = 32'd0;
        else if (we && (rd==rs1)) rd1 = wd;
        else rd1 = registers [rs1];
        
        if (rs2 == 5'd0) rd2 = 32'd0;
        else if (we && (rd==rs2)) rd2 = wd;
        else rd2 = registers [rs2];
    end    

    always_ff @(posedge clk) begin
        if (reset) begin
            for (int i = 0; i < 32; i++) begin
                registers[i] <= 32'd0;
            end
        end else if (we && rd != 5'd0) begin
            registers[rd] <= wd;
        end
    end    

endmodule