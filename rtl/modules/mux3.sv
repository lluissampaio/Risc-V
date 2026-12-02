module mux3(
    input logic[31:0] srcA, srcB, srcC,
    input logic[1:0] sel,
    output logic[31:0] result
);
    always_comb begin
        case (sel)
            2'b00: result = srcA;
            2'b01: result = srcB;
            2'b10: result = srcC;
            default: result = srcA;
        endcase
    end
endmodule