`timescale 1ns/1ps
module mac_tb;
    reg clk = 0, rst_n = 0, clear = 0, en = 0;
    reg signed [11:0] a = 0, b = 0;
    wire signed [27:0] acc;
    reg signed [27:0] expected = 0;
    integer samples = 0;
    signed_mac dut(.*);
    always #20 clk = ~clk;

    task automatic sample(input bit run, zero, enabled, input signed [11:0] lhs, rhs);
        longint signed result;
        @(negedge clk);
        #2;
        rst_n = run;
        clear = zero;
        en = enabled;
        a = lhs;
        b = rhs;
        @(posedge clk);
        #18;
        result = lhs;
        result = result * rhs;
        if (!run || zero) expected = 0;
        else if (enabled) expected = expected + result;
        if (acc !== expected)
            $fatal(1, "sample=%0d a=%0d b=%0d expected=%0d actual=%0d", samples, lhs, rhs, expected, acc);
        samples = samples + 1;
    endtask

    initial begin
        sample(0, 1, 1, 12'sd313, -12'sd5);
        sample(1, 0, 1, -12'sd17, 12'sd5);
        sample(1, 0, 0, -12'sd2048, -12'sd2048);
        sample(1, 0, 1, -12'sd9, -12'sd7);
        sample(1, 0, 1, -12'sd2048, 12'sd2047);
        sample(1, 1, 1, 12'sd911, 12'sd777);
        sample(1, 0, 1, -12'sd2048, -12'sd2048);
        sample(1, 0, 1, 12'sd2047, 12'sd2047);
        sample(1, 0, 0, 12'sd1999, -12'sd2000);
        sample(0, 0, 0, -12'sd111, 12'sd505);
        sample(1, 0, 1, 12'sd1, -12'sd1);
        sample(1, 0, 1, -12'sd1, 12'sd1);
        if (samples != 12) $fatal(1, "Incomplete public samples");
        $display("MAC_PASS samples=%0d", samples);
        $finish;
    end
endmodule
