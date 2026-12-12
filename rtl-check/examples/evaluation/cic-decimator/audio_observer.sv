module audio_observer;
    time drive_tick;
    integer seed;
    initial begin
        if (!$value$plusargs("CIC_SEED=%d",seed)) seed=37;
        $display("RTL_WAVE_SEED|CIC_SEED|%0d",seed);
    end
    always @(audio_tb.driven) begin
        drive_tick=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst=%b,in_valid=%b,out_ready=%b,in_sample=%b",drive_tick,
                 audio_tb.rst,audio_tb.in_valid,audio_tb.out_ready,audio_tb.in_sample);
    end
    always @(audio_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                 drive_tick,$simtime(),audio_tb.scene,audio_tb.expected_ready,audio_tb.pending,audio_tb.in_ready,audio_tb.out_valid);
        if (audio_tb.check_value)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|value|out_sample=%b|out_sample=%b",
                     drive_tick,$simtime(),audio_tb.scene,audio_tb.pending_sample,audio_tb.out_sample);
    end
endmodule
