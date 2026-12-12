`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module div_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(div_tb.driven) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|rst=%b,in_valid=%b,out_ready=%b,signed_mode=%b,dividend=%b,divisor=%b",
                 drive_tick,div_tb.rst,div_tb.in_valid,div_tb.out_ready,div_tb.signed_mode,div_tb.dividend,div_tb.divisor);
    end
    always @(div_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                 drive_tick,$time,div_tb.scene,div_tb.expected_ready,div_tb.expected_valid,
                 div_tb.in_ready,div_tb.out_valid);
        if (div_tb.expected_valid)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|value|quotient=%b,remainder=%b|quotient=%b,remainder=%b",
                     drive_tick,$time,div_tb.scene,div_tb.expected_q,div_tb.expected_r,
                     div_tb.quotient,div_tb.remainder);
    end
endmodule
