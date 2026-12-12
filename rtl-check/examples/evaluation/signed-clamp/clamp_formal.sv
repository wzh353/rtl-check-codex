module clamp_formal #(parameter integer IW=9, OW=5) (
    input wire signed [IW-1:0] sample,
    output wire signed [OW-1:0] value, expected,
    output wire [IW-1:0] raw_sample,
    output wire clipped
);
    signed_clamp #(.IW(IW),.OW(OW)) dut(.sample(sample),.value(value),.clipped(clipped));
    assign raw_sample = sample;
    wire fits = sample == $signed({{(IW-OW){sample[OW-1]}},sample[OW-1:0]});
    assign expected = fits ? sample[OW-1:0] : {sample[IW-1],{(OW-1){!sample[IW-1]}}};
    always @* begin
        rail_value: assert (value == expected);
        saturation_flag: assert (clipped == !fits);
        negative_limit: cover (sample == {1'b1,{(IW-1){1'b0}}});
        above_positive_rail: cover (!fits && raw_sample == (1 << (OW-1)));
        passes_minus_one: cover (&sample && fits);
    end
endmodule
