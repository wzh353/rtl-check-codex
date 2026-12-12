module slot_observer;
    time drive_tick;
    integer seed;
    initial begin
        if (!$value$plusargs("AUDIO_SEED=%d",seed)) seed=73;
        $display("RTL_WAVE_SEED|AUDIO_SEED|%0d",seed);
    end
    always @(slots_tb.drove) begin
        drive_tick=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,ws=%b,sd=%b",drive_tick,slots_tb.rst_n,slots_tb.ws,slots_tb.sd);
    end
    task automatic record(input string site);
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|%s|word_valid=%b,sample_channel=%b,sample=%b|word_valid=%b,sample_channel=%b,sample=%b",
            drive_tick,$simtime(),slots_tb.scene,site,
            slots_tb.expected_valid,slots_tb.expected_channel,slots_tb.expected_sample,
            slots_tb.word_valid,slots_tb.sample_channel,slots_tb.sample);
    endtask
    always @(slots_tb.before_edge) record("before");
    always @(slots_tb.after_edge) record("after");
endmodule
