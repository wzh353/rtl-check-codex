`timescale 1ns/1ps

module offset_tb #(parameter integer TEST_WIDTH = 8, parameter integer TEST_BIAS = 0);
    reg signed [TEST_WIDTH-1:0] sample;
    wire signed [TEST_WIDTH-1:0] shifted;
    wire [0:TEST_WIDTH-1] mask_out;
    reg signed [TEST_WIDTH-1:0] expected;

    pango_offset #(.WIDTH(TEST_WIDTH), .BIAS(TEST_BIAS)) dut (sample, shifted, mask_out);

    initial begin
        if (!$test$plusargs("CHECK_OFFSET"))
            $fatal(1, "CHECK_OFFSET enables the public offset test");
        if (dut.WIDTH != 5 || dut.BIAS != -3 || $bits(dut.BIAS) != 4 ||
            $left(dut.MASK) != 0 || $right(dut.MASK) != 4 || dut.CAPACITY < 0)
            $fatal(1, "The DUT parameter width, sign or range changed");
        for (integer value = -16; value < 16; value = value + 1) begin
            sample = value;
            expected = value - 3;
            #1;
            if (shifted !== expected || mask_out !== 5'b11111)
                $fatal(1, "sample=%0d expected=%0d actual=%0d mask=%b", sample, expected, shifted, mask_out);
        end
        $display("PANGO_OFFSET_PASS samples=32");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
