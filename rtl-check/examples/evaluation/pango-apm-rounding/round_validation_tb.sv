`timescale 1ns/1ps
module round_validation_tb;
    logic clk = 0, rst_n = 1, en = 0;
    logic signed [7:0] a = 0, b = 0, c = 0, d = 0;
    wire signed [7:0] left, right;
    integer expected_left, expected_right;
    integer pairs = 0, holds = 0;
    scale_pair dut(clk, rst_n, en, a, b, c, d, left, right);
    always #5 clk = ~clk;

    function automatic integer reference(input integer raw);
        integer magnitude, quotient, remainder, signed_result;
        magnitude = raw < 0 ? -raw : raw;
        quotient = magnitude / 128;
        remainder = magnitude % 128;
        if (2 * remainder > 128 || (2 * remainder == 128 && quotient % 2 == 1))
            quotient = quotient + 1;
        signed_result = raw < 0 ? -quotient : quotient;
        if (signed_result > 127) reference = 127;
        else if (signed_result < -128) reference = -128;
        else reference = signed_result;
    endfunction

    task automatic sample(input integer want_left, want_right);
        @(posedge clk);
        #1;
        if (32'($signed(left)) !== want_left || 32'($signed(right)) !== want_right)
            $fatal(1, "Q7 round sweep (%0d,%0d) (%0d,%0d) got %0d,%0d expected %0d,%0d",
                a, b, c, d, left, right, want_left, want_right);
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
                expected_left = reference(x * y);
                expected_right = reference((-1 - x) * (-1 - y));
                sample(expected_left, expected_right);
                pairs = pairs + 1;
            end
            @(negedge clk);
            en = 0;
            {a, b, c, d} = 32'h817f0180;
            sample(expected_left, expected_right);
            holds = holds + 1;
        end
        @(negedge clk);
        rst_n = 0;
        en = 1;
        sample(0, 0);
        $display("ROUND_VALIDATED pairs=%0d holds=%0d resets=2", pairs, holds);
        $finish;
    end
endmodule
