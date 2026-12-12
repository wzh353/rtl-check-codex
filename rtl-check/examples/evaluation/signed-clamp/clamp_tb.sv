`timescale 1ns/1ps
module clamp_tb;
    reg signed [8:0] sample;
    wire signed [4:0] value;
    wire clipped;
    signed_clamp dut(.*);
    task automatic in_range(input integer drive);
        sample=drive; #1;
        if (value !== drive || clipped !== 1'b0) $fatal(1,"in-range input %0d",drive);
    endtask
    initial begin
        in_range(-1); in_range(0); in_range(7);
        $display("CLAMP_PASS"); $finish;
    end
endmodule
