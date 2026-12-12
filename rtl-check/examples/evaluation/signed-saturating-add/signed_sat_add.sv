module signed_sat_add #(
    parameter integer WIDTH = 8
) (
    input  logic signed [WIDTH-1:0] a,
    input  logic signed [WIDTH-1:0] b,
    output logic signed [WIDTH-1:0] sum,
    output logic saturated
);
    localparam logic signed [WIDTH:0] MAXIMUM = {2'b00, {(WIDTH-1){1'b1}}};
    localparam logic signed [WIDTH:0] MINIMUM = {2'b11, {(WIDTH-1){1'b0}}};
    logic signed [WIDTH:0] widened_sum;

    assign widened_sum = $signed({a[WIDTH-1], a}) + $signed({b[WIDTH-1], b});

    always_comb begin
        saturated = 1'b1;
        if (widened_sum > MAXIMUM)
            sum = MAXIMUM[WIDTH-1:0];
        else if (widened_sum < MINIMUM)
            sum = MINIMUM[WIDTH-1:0];
        else begin
            sum = widened_sum[WIDTH-1:0];
            saturated = 1'b0;
        end
    end
endmodule
