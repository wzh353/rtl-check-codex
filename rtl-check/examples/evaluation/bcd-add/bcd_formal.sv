module bcd_formal(input [7:0] a, b, input carry_in, output [7:0] sum, output carry_out);
    bcd_add dut(.*);
    function automatic [8:0] decimal_value(input [7:0] packed_digits);
        decimal_value = 9'd10 * packed_digits[7:4] + packed_digits[3:0];
    endfunction
    wire [8:0] total = decimal_value(a) + decimal_value(b) + carry_in;
    wire crosses_100 = (a == 8'h99 && b == 0 && carry_in);
    always @* begin
        valid_inputs: assume(a[7:4] <= 9 && a[3:0] <= 9 && b[7:4] <= 9 && b[3:0] <= 9);
        valid_digits: assert(sum[7:4] <= 9 && sum[3:0] <= 9);
        arithmetic: assert(decimal_value(sum) + (carry_out ? 9'd100 : 9'd0) == total);
        carry_at_100: cover(crosses_100 && carry_out);
        zero_at_100: cover(crosses_100 && sum == 0);
        units_only: cover(a == 8'h09 && b == 8'h01 && !carry_in && sum == 8'h10 && !carry_out);
    end
endmodule
