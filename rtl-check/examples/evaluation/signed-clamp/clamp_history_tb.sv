`timescale 1ns/1ps
module clamp_history_tb;
    reg signed [8:0] sample;
    wire signed [4:0] five;
    wire signed [2:0] three;
    wire clip_five,clip_three;
    signed_clamp #(.OW(5)) d5(.sample(sample),.value(five),.clipped(clip_five));
    signed_clamp #(.OW(3)) d3(.sample(sample),.value(three),.clipped(clip_three));
    integer x,expected_five,expected_three;
    initial begin
        for (x=-256;x<=255;x=x+1) begin
            sample=x; #1;
            expected_five=(x < -16) ? -16 : (x > 15) ? 15 : x;
            expected_three=(x < -4) ? -4 : (x > 3) ? 3 : x;
            if (five !== expected_five || clip_five !== (x != expected_five)) $fatal(1,"five bits at %0d",x);
            if (three !== expected_three || clip_three !== (x != expected_three)) $fatal(1,"three bits at %0d",x);
        end
        $display("CLAMP_HISTORY signed_inputs=512 output_widths=2 comparisons=1024");
        $display("CLAMP_HISTORY_PASS"); $finish;
    end
endmodule
