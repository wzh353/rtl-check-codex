`timescale 1ns/1ps
module round_tb;
    logic clk = 0, rst_n = 1, en = 0;
    logic signed [7:0] a = 0, b = 0, c = 0, d = 0;
    wire signed [7:0] left, right;
    logic signed [7:0] expected_left, expected_right;
    integer samples = 0;
    string scenario;
    scale_pair dut(clk, rst_n, en, a, b, c, d, left, right);
    always #60 clk = ~clk;

    task automatic step(input string label_text, input logic reset_n, enable,
        input logic signed [7:0] lhs_a, lhs_b, rhs_a, rhs_b, lhs, rhs);
        @(negedge clk);
        {rst_n, en, a, b, c, d} = {reset_n, enable, lhs_a, lhs_b, rhs_a, rhs_b};
        @(posedge clk);
        #45;
        scenario = label_text;
        expected_left = lhs;
        expected_right = rhs;
        samples = samples + 1;
        if (left !== expected_left || right !== expected_right)
            $fatal(1, "Q7 round sample %0d got %0d,%0d expected %0d,%0d", samples, left, right, lhs, rhs);
    endtask

    initial begin
        step("Reset with enable", 0, 1, -128, -128, 127, -128, 0, 0);
        step("Negative and positive ties", 1, 1, -7, 64, 5, 64, -4, 2);
        step("Ties to the other even neighbors", 1, 1, 7, 64, -5, 64, 4, -2);
        step("Saturation and negative full scale", 1, 1, -128, -128, -128, 127, 127, -127);
        step("Fraction below and above half", 1, 1, 1, 63, -1, 65, 0, -1);
        step("Hold while both input pairs change", 1, 0, 127, 127, 127, 127, 0, -1);
        step("Reset during hold", 0, 0, 7, 64, 7, 64, 0, 0);
        step("Positive full-scale operands", 1, 1, 127, 127, 64, 63, 126, 32);
        step("Opposite half signs", 1, 1, 1, 65, -1, 63, 1, 0);
        $display("ROUND_PASS samples=%0d", samples);
        $finish;
    end
endmodule
