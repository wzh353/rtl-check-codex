module pango_offset #(
    parameter integer WIDTH = 8,
    parameter logic signed [3:0] BIAS = -2,
    parameter logic [0:WIDTH-1] MASK = '1,
    parameter byte unsigned CAPACITY = 8'hff
) (
    input  wire signed [WIDTH-1:0] sample,
    output wire signed [WIDTH-1:0] shifted,
    output wire [0:WIDTH-1] mask_out
);
    assign shifted = sample + BIAS;
    assign mask_out = MASK & CAPACITY;
endmodule
