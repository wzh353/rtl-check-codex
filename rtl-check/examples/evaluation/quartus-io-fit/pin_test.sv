module pin_test(input wire clk, input wire [0:0] data, output reg [80:0] q);
    always @(posedge clk) q <= {q[79:0],data};
endmodule