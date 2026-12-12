`timescale 1ns/1ps
module signed_sat_add_validation;
    logic signed [7:0] a, b;
    wire signed [7:0] sum;
    wire saturated;
    integer checked = 0;
    integer positive_clips = 0;
    integer negative_clips = 0;

    signed_sat_add #(.WIDTH(8)) dut (.a, .b, .sum, .saturated);

    initial begin
        for (integer lhs = -128; lhs <= 127; lhs = lhs + 1) begin
            for (integer rhs = -128; rhs <= 127; rhs = rhs + 1) begin
                integer exact_sum, expected;
                logic clipped;
                a = lhs[7:0];
                b = rhs[7:0];
                exact_sum = lhs + rhs;
                expected = exact_sum;
                clipped = exact_sum > 127 || exact_sum < -128;
                if (exact_sum > 127) begin
                    expected = 127;
                    positive_clips = positive_clips + 1;
                end else if (exact_sum < -128) begin
                    expected = -128;
                    negative_clips = negative_clips + 1;
                end
                #1;
                if (sum !== expected[7:0] || saturated !== clipped)
                    $fatal(1, "independent mismatch a=%0d b=%0d exact=%0d actual=%0d sat=%b",
                        lhs, rhs, exact_sum, sum, saturated);
                checked = checked + 1;
            end
        end
        if (checked != 65536 || positive_clips != 8128 || negative_clips != 8256)
            $fatal(1, "unexpected signed boundary coverage");
        $display("SIGNED_SAT_PASS pairs=%0d positive_clips=%0d negative_clips=%0d",
            checked, positive_clips, negative_clips);
        $finish;
    end
endmodule
