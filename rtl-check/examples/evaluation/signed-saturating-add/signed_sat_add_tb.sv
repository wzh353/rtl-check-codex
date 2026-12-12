`timescale 1ns/1ps
module signed_sat_add_tb;
    logic signed [7:0] a, b;
    wire signed [7:0] sum;
    wire saturated;

    signed_sat_add #(.WIDTH(8)) dut (.a, .b, .sum, .saturated);

    task automatic check_sum(input integer lhs, rhs, wanted, input logic clipped);
        a = lhs[7:0];
        b = rhs[7:0];
        #1;
        if (sum !== wanted[7:0] || saturated !== clipped)
            $fatal(1, "a=%0d b=%0d expected sum=%0d sat=%b actual sum=%0d sat=%b",
                lhs, rhs, wanted, clipped, sum, saturated);
    endtask

    initial begin
        check_sum(0, 0, 0, 0);
        check_sum(100, -100, 0, 0);
        check_sum(126, 1, 127, 0);
        check_sum(-127, -1, -128, 0);
        check_sum(127, 1, 127, 1);
        check_sum(-128, -1, -128, 1);
        check_sum(127, 127, 127, 1);
        check_sum(-128, -128, -128, 1);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
