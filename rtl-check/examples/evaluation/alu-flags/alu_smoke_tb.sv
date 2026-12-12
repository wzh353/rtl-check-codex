`timescale 1ns/1ps
module alu_smoke_tb;
    reg [7:0] a, b;
    reg sub, carry_in;
    wire [7:0] result;
    wire carry_out, overflow, negative, zero;
    binary_alu dut(.*);
    initial begin
        a=8'd4; b=8'd7; sub=0; carry_in=0; #1;
        if (result !== 8'd11 || {carry_out,overflow,negative,zero} !== 4'b0000)
            $fatal(1,"Small addition");
        a=8'd9; b=8'd3; sub=1; carry_in=1; #1;
        if (result !== 8'd6) $fatal(1,"Small subtraction");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
