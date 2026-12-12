module carry_add #(parameter integer WIDTH = 8) (
    input  wire [WIDTH-1:0] left, right,
    input  wire             saturate,
    output wire [WIDTH-1:0] sum,
    output wire             carry
);
    wire [WIDTH:0] full_sum = {1'b0, left} + {1'b0, right};
    assign carry = full_sum[WIDTH];
    assign sum = saturate && carry ? {WIDTH{1'b1}} : full_sum[WIDTH-1:0];
endmodule
