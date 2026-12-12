`timescale 1ns/1ps
module byte_lane_smoke_tb;
    reg [4095:0] data;
    reg [511:0] strobes;
    reg [8:0] sel;
    reg enable;
    wire [7:0] byte_out;
    wire strobe_out;
    byte_lane dut(.*);
    initial begin
        data=0; strobes=0; data[7:0]=8'hff; strobes[0]=1; sel=0; enable=1; #1;
        if ({byte_out,strobe_out} !== {8'hff,1'b1}) $fatal(1,"First lane");
        enable=0; #1;
        if ({byte_out,strobe_out} !== 9'b0) $fatal(1,"Disabled");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
