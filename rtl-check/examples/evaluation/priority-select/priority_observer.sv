module priority_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(priority_select_tb.drove) begin
        drive_tick = $simtime();
        $display("RTL_WAVE_DRIVE|%0d|requests=%b", drive_tick, priority_select_tb.requests);
    end
    always @(priority_select_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|priority|valid=%b,index=%b|valid=%b,index=%b",
                 drive_tick, $simtime(), priority_select_tb.scene,
                 priority_select_tb.expected[2], priority_select_tb.expected[1:0],
                 priority_select_tb.valid, priority_select_tb.index);
endmodule
