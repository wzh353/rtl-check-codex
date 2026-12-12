`timescale 1ns/1ps
module hamming_smoke_tb;
    reg clk=0, rst_n=0, in_valid=0;
    reg [7:0] codeword=0;
    wire out_valid, corrected, uncorrectable;
    wire [3:0] data;
    hamming84_rx dut(.*);
    always #5 clk=~clk;
    initial begin
        @(posedge clk); #1;
        if ({out_valid,corrected,uncorrectable} !== 0) $fatal(1,"reset flags");
        @(negedge clk); rst_n=1; in_valid=1; codeword=8'hff;
        @(posedge clk); #1;
        if ({out_valid,corrected,uncorrectable,data} !== {3'b100,4'hf}) $fatal(1,"clean F");
        @(negedge clk); codeword=0;
        @(posedge clk); #1;
        if ({out_valid,corrected,uncorrectable,data} !== {3'b100,4'h0}) $fatal(1,"clean 0");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
