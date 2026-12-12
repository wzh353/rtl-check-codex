`timescale 1ns/1ps

module rounding_reset_tb;
    logic clk = 0, rst_n = 0;
    logic in_valid = 0, out_ready = 1;
    logic signed [9:0] in_data = 0;
    wire in_ready, out_valid;
    wire signed [5:0] out_data;
    rounding_stage dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        in_valid = 1;
        in_data = -14;
        out_ready = 0;
        @(negedge clk);
        in_valid = 0;
        if (out_valid !== 1'b1 || out_data !== -6'sd4)
            $fatal(1, "expected the rounded negative result in the stalled slot");
        rst_n = 0;
        #1;
        if (out_valid !== 1'b1 || out_data !== -6'sd4)
            $fatal(1, "synchronous reset changed the result before the edge");
        @(posedge clk);
        #1;
        if (out_valid !== 1'b0 || in_ready !== 1'b1)
            $fatal(1, "reset must flush a rounded result under backpressure");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
