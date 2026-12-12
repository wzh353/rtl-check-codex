`timescale 1ns/1ps
module carry_add_tb;
    reg  [3:0] left, right;
    reg        saturate;
    wire [3:0] sum;
    wire       carry;

    carry_add #(.WIDTH(4)) dut (.*);

    task automatic check(
        input [3:0] a, b,
        input       sat, expected_carry,
        input [3:0] expected_sum
    );
        left = a;
        right = b;
        saturate = sat;
        #1;
        if ({carry, sum} !== {expected_carry, expected_sum})
            $fatal(1, "left=%0d right=%0d saturate=%b expected carry=%b sum=%0d got carry=%b sum=%0d",
                a, b, sat, expected_carry, expected_sum, carry, sum);
    endtask

    initial begin
        check(0, 0, 0, 0, 0);
        check(2, 3, 0, 0, 5);
        check(14, 3, 0, 1, 1);
        check(14, 3, 1, 1, 15);
        check(15, 15, 1, 1, 15);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
