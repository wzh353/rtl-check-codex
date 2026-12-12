module bcd_global_formal (
    input [7:0] drive_a, drive_b,
    input drive_carry,
    output [7:0] sum,
    output carry_out
);
    reg [7:0] a = 0, b = 0;
    reg carry_in = 0;
    reg [1:0] history = 0;
    bcd_add dut(.*);

    function automatic [8:0] decimal_value(input [7:0] digits);
        decimal_value = 9'd10 * digits[7:4] + digits[3:0];
    endfunction

    wire [8:0] expected = decimal_value(a) + decimal_value(b) + carry_in;
    initial setup: assume(drive_a == 8'h99 && drive_b == 0 && drive_carry);

    always @($global_clock) begin
        valid_drives: assume(drive_a[7:4] <= 9 && drive_a[3:0] <= 9 &&
                             drive_b[7:4] <= 9 && drive_b[3:0] <= 9);
        {a, b, carry_in} <= {drive_a, drive_b, drive_carry};
        history <= {history[0], 1'b1};

        valid_digits: assert(sum[7:4] <= 9 && sum[3:0] <= 9);
        expected_total: assert(decimal_value(sum) + (carry_out ? 9'd100 : 9'd0) == expected);
        if (history[0]) begin
            staged_old_input: assert(a == $past(drive_a) && b == $past(drive_b) &&
                                     carry_in == $past(drive_carry));
            carry_after_staging: cover(a == 8'h99 && b == 0 && carry_in &&
                                       !drive_carry && carry_out && sum == 0);
        end
        if (history[1]) begin
            tens_after_hundred: cover($past(drive_a, 2) == 8'h99 && $past(drive_b, 2) == 0 &&
                                      $past(drive_carry, 2) && a == 8'h09 && b == 8'h01 &&
                                      !carry_in && sum == 8'h10 && !carry_out);
        end
    end
endmodule
