module ddr_input (
    input  wire       clk,
    input  wire [3:0] pad,
    output reg  [3:0] rise_q,
    output reg  [3:0] fall_q
);
    always @(posedge clk)
        rise_q <= pad;

    always @(negedge clk)
        fall_q <= pad;
endmodule
