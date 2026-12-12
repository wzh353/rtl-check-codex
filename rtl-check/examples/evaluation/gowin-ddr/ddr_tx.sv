module ddr_tx (
    input wire clk, valid,
    input wire [1:0] rising_data, falling_data,
    output wire [1:0] tx
);
    wire [3:0] pair = valid ? {falling_data,rising_data} : 4'b0000;
`ifdef PORTABLE_DDR
    reg [3:0] capture, delayed, active;
    always @(posedge clk) begin
        capture <= pair;
        delayed <= capture;
        active <= delayed;
    end
    assign tx = clk ? active[1:0] : active[3:2];
`else
    genvar lane;
    generate for (lane=0; lane<2; lane=lane+1) begin : pads
        ODDR driver(.Q0(tx[lane]), .Q1(), .D0(pair[lane]), .D1(pair[lane+2]),
                    .TX(1'b0), .CLK(clk));
    end endgenerate
`endif
endmodule
