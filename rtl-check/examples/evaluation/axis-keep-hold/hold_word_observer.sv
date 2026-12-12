`ifndef __ICARUS__
`timescale 1fs/1fs
`endif
module hold_word_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    function automatic time tick_now();
`ifdef __ICARUS__
        return $simtime();
`else
        return $time;
`endif
    endfunction

    always @(hold_word_tb.drove) begin
        drive_tick=tick_now();
        $display("RTL_WAVE_DRIVE|%0d|offered=%b,out_ready=%b",drive_tick,hold_word_tb.offered,hold_word_tb.out_ready);
    end
    always @(hold_word_tb.checked) begin
        if (tick_now()!=0)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|Masked word|control|out_valid=1,out_keep=%b|out_valid=%b,out_keep=%b",
                drive_tick,tick_now(),hold_word_tb.expected_keep,hold_word_tb.out_valid,hold_word_tb.out_keep);
    end
endmodule
