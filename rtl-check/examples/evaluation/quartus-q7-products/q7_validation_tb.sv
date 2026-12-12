`timescale 1ns/1ps
module q7_validation_tb;
    logic clk = 0, rst_n = 1, en = 0;
    logic signed [7:0] a = 0, b = 0, c = 0, d = 0;
    wire signed [15:0] left, right;
    integer sweep = 0, holds = 0;
    integer reference_left, reference_right;
    q7_products dut(clk, rst_n, en, a, b, c, d, left, right);
    always #5 clk = ~clk;

    task automatic sample(input integer expected_left, expected_right);
        @(posedge clk);
        #1;
        if (32'($signed(left)) !== expected_left || 32'($signed(right)) !== expected_right)
            $fatal(1, "Q7 sweep (%0d,%0d) (%0d,%0d) got %0d,%0d expected %0d,%0d",
                a, b, c, d, left, right, expected_left, expected_right);
    endtask

    initial begin
        @(negedge clk);
        rst_n = 0;
        sample(0, 0);
        for (integer x = -128; x < 128; x = x + 1) begin
            for (integer y = -128; y < 128; y = y + 1) begin
                @(negedge clk);
                rst_n = 1;
                en = 1;
                a = x;
                b = y;
                c = -1 - x;
                d = -1 - y;
                reference_left = x * y;
                reference_right = (-1 - x) * (-1 - y);
                sample(reference_left, reference_right);
                sweep = sweep + 1;
            end
            @(negedge clk);
            en = 0;
            {a, b, c, d} = 32'h817f0180;
            sample(reference_left, reference_right);
            holds = holds + 1;
        end
        @(negedge clk);
        rst_n = 0;
        en = 1;
        sample(0, 0);
        $display("Q7_VALIDATED sweep=%0d holds=%0d resets=2", sweep, holds);
        $finish;
    end
endmodule
