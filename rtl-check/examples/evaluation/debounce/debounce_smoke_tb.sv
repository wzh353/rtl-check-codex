`timescale 1ns/1ps
module debounce_smoke_tb;
    reg clk=0, rst_n=0, enable=1, sample=0;
    wire level;
    debounce3 dut(.*);
    always #5 clk = ~clk;

    initial begin
        @(posedge clk); #1;
        if (level !== 0) $fatal(1,"Reset level");
        @(negedge clk); rst_n=1; sample=1;
        repeat (5) @(posedge clk); #1;
        if (level !== 1) $fatal(1,"Held press");
        @(negedge clk); enable=0; sample=0; #1;
        if (level !== 0) $fatal(1,"Bypass");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
