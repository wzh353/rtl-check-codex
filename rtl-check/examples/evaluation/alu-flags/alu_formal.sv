module alu_formal(input wire [7:0] a, b, input wire sub, carry_in,
                  output wire [7:0] result, output wire carry_out, overflow, negative, zero);
    binary_alu dut(.*);
    wire signed [9:0] sa = $signed({{2{a[7]}},a});
    wire signed [9:0] sb = $signed({{2{b[7]}},b});
    wire signed [9:0] ci = carry_in ? 10'sd1 : 10'sd0;
    wire signed [9:0] total = sub ? sa - sb + ci - 10'sd1 : sa + sb + ci;
    wire [8:0] unsigned_sum = {1'b0,a} + {1'b0,b} + carry_in;
    wire [8:0] subtrahend = {1'b0,b} + !carry_in;
    wire carry_expected = sub ? ({1'b0,a} >= subtrahend) : unsigned_sum[8];

    always @* begin
        low_byte: assert (result == total[7:0]);
        carry_convention: assert (carry_out == carry_expected);
        signed_range: assert (overflow == (total < -10'sd128 || total > 10'sd127));
        result_flags: assert (negative == total[7] && zero == (total[7:0] == 0));
        positive_overflow: cover (!sub && a==8'h7f && b==0 && carry_in && result==8'h80 && overflow && !carry_out);
        unsigned_wrap: cover (!sub && a==8'hff && b==1 && !carry_in && zero && carry_out && !overflow);
        subtract_borrow: cover (sub && a==0 && b==0 && !carry_in && result==8'hff && !carry_out && !overflow);
        negative_overflow: cover (sub && a==8'h80 && b==1 && carry_in && result==8'h7f && overflow && carry_out);
    end
endmodule
