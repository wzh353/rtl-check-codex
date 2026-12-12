`timescale 1ns/1ps
module crc_smoke_tb;
    reg clk=0, rst_n=0, start=0, enable=0;
    reg [7:0] data=0;
    wire [7:0] crc;
    crc8_stream dut(.*);
    always #5 clk=~clk;
    integer i;
    initial begin
        @(negedge clk); rst_n=1; enable=1;
        for (i=0; i<9; i=i+1) begin
            data=8'h31+i; @(negedge clk);
        end
        if (crc!==8'hf4) $fatal(1,"CRC check vector expected f4, got %h",crc);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
