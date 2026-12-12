module q7_products (
    input wire clk, rst_n, en,
    input wire signed [7:0] a, b, c, d,
    output reg signed [15:0] left, right
);
    wire signed [15:0] left_product = a * b;
    wire signed [15:0] right_product = c * d;
    always @(posedge clk) begin
        if (!rst_n) begin
            left <= 0;
            right <= 0;
        end else if (en) begin
            left <= left_product;
            right <= right_product;
        end
    end
endmodule
