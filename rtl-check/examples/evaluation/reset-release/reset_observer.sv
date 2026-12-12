module reset_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(reset_release_tb.drove) begin
        drive_tick=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|arst_n=%b",drive_tick,reset_release_tb.arst_n);
    end
    always @(reset_release_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|release|released=%b|released=%b",drive_tick,$simtime(),
                 reset_release_tb.scene,reset_release_tb.expected,reset_release_tb.released);
endmodule
