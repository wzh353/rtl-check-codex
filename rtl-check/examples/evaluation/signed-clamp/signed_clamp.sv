module signed_clamp #(parameter integer IW=9, OW=5) (
    input  wire signed [IW-1:0] sample,
    output wire signed [OW-1:0] value,
    output wire clipped
);
    localparam signed [OW-1:0] MAXIMUM = {1'b0, {(OW-1){1'b1}}};
    localparam signed [OW-1:0] MINIMUM = {1'b1, {(OW-1){1'b0}}};
    wire above = sample > MAXIMUM;
    wire below = sample < MINIMUM;
    assign clipped = above || below;
    assign value = above ? MAXIMUM : below ? MINIMUM : sample[OW-1:0];
endmodule
