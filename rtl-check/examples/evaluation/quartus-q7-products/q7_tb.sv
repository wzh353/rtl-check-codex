`timescale 1ns/1ps
module q7_tb;
    logic clk = 0, rst_n = 1, en = 0;
    logic signed [7:0] a = 0, b = 0, c = 0, d = 0;
    wire signed [15:0] left, right;
    logic signed [15:0] expected_left, expected_right;
    string scenario;
    integer samples = 0;
    q7_products dut(clk, rst_n, en, a, b, c, d, left, right);
    always #5 clk = ~clk;

    task automatic step(input string label_text, input logic reset_n, enable,
        input logic signed [7:0] lhs_a, lhs_b, rhs_a, rhs_b,
        input logic signed [15:0] lhs, rhs);
        @(negedge clk);
        {rst_n, en, a, b, c, d} = {reset_n, enable, lhs_a, lhs_b, rhs_a, rhs_b};
        @(posedge clk);
        #1;
        scenario = label_text;
        expected_left = lhs;
        expected_right = rhs;
        samples = samples + 1;
        if (left !== expected_left || right !== expected_right)
            $fatal(1, "Q7 sample %0d got %0d,%0d expected %0d,%0d", samples, left, right, lhs, rhs);
    endtask

    initial begin
        step("Reset with enable", 0, 1, -128, 127, -17, 5, 0, 0);
        step("Negative products", 1, 1, -17, 5, 127, -128, -85, -16256);
        step("Hold with changing inputs", 1, 0, -128, -128, 15, -126, -85, -16256);
        step("Full positive product", 1, 1, -128, -128, 127, 127, 16384, 16129);
        step("Signed edges", 1, 1, -128, 1, -1, -1, -128, 1);
        step("Zero and positive", 1, 1, 0, -128, 15, 14, 0, 210);
        step("Reset during hold", 0, 0, 64, -64, 5, 6, 0, 0);
        step("Restart", 1, 1, 127, -127, -127, 127, -16129, -16129);
        step("Binary point example", 1, 1, 64, -64, -64, -64, -4096, 4096);
        $display("Q7_PASS samples=%0d", samples);
        $finish;
    end
endmodule
