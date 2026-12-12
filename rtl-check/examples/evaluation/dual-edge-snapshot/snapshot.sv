module snapshot (
    input wire push_clk,
    input wire pop_clk,
    input wire [7:0] payload,
    output reg [7:0] pushed = 0,
    output reg [7:0] popped = 0
);
    always @(posedge push_clk) pushed <= payload;
    always @(negedge pop_clk) popped <= payload;
endmodule
