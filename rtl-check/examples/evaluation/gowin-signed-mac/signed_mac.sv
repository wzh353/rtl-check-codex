module signed_mac (
    input wire clk, rst_n, clear, en,
    input wire signed [11:0] a, b,
    output reg signed [27:0] acc
);
    wire signed [23:0] product = a * b;
    wire signed [27:0] term = product;
    always @(posedge clk) begin
        if (!rst_n || clear) acc <= 0;
        else if (en) acc <= acc + term;
    end
endmodule
