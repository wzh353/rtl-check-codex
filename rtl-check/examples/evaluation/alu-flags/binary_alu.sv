module binary_alu(input wire [7:0] a, b, input wire sub, carry_in,
                  output wire [7:0] result, output wire carry_out, overflow, negative, zero);
    wire [7:0] addend = sub ? ~b : b;
    wire [8:0] extended = {1'b0,a} + {1'b0,addend} + carry_in;

    assign result = extended[7:0];
    assign carry_out = extended[8];
    assign overflow = !(a[7] ^ addend[7]) && (a[7] ^ result[7]);
    assign negative = result[7];
    assign zero = (result == 8'h00);
endmodule
