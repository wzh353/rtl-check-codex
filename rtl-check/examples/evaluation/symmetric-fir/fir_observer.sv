`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module fir_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(fir_tb.driven) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|rst=%b,in_valid=%b,out_ready=%b,in_sample=%b",
                 drive_tick,fir_tb.rst,fir_tb.in_valid,fir_tb.out_ready,fir_tb.in_sample);
    end
    always @(fir_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                 drive_tick,$time,fir_tb.scene,fir_tb.space,fir_tb.pending,fir_tb.in_ready,fir_tb.out_valid);
        if (fir_tb.pending)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|sample|out_sample=%b|out_sample=%b",
                     drive_tick,$time,fir_tb.scene,fir_tb.expected,fir_tb.out_sample);
    end
endmodule
