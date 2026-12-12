module byte_lane(input wire [4095:0] data, input wire [511:0] strobes,
                 input wire [8:0] sel, input wire enable,
                 output wire [7:0] byte_out, output wire strobe_out);
    wire [7:0] selected = data[{sel,3'b000} +: 8];
    assign byte_out = enable ? selected : 8'h00;
    assign strobe_out = enable && strobes[sel];
endmodule
