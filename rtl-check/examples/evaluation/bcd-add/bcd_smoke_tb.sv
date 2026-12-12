`timescale 1ns/1ps
module bcd_smoke_tb;
    reg [7:0] a,b;
    reg carry_in;
    wire [7:0] sum;
    wire carry_out;
    bcd_add dut(.*);
    initial begin
        a=8'h12; b=8'h23; carry_in=0; #1;
        if ({carry_out,sum} !== 9'h035) $fatal(1,"12 + 23");
        a=8'h30; b=8'h02; carry_in=1; #1;
        if ({carry_out,sum} !== 9'h033) $fatal(1,"30 + 02 + 1");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
