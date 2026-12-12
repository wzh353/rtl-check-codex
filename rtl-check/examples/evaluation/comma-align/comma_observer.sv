`ifndef __ICARUS__
`timescale 1fs/1fs
`endif
module comma_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    function automatic time observed_tick();
`ifdef __ICARUS__
        return $simtime();
`else
        return $time;
`endif
    endfunction

    always @(comma_align_tb.drove) begin
        drive_tick = observed_tick();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,rx_valid=%b,rx_raw=%b", drive_tick,
            comma_align_tb.rst_n, comma_align_tb.rx_valid, comma_align_tb.rx_raw);
    end

    always @(comma_align_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|boundary|locked=%b,align_phase=%b,aligned_valid=%b,aligned_word=%b|locked=%b,align_phase=%b,aligned_valid=%b,aligned_word=%b",
            drive_tick, observed_tick(), comma_align_tb.scene, comma_align_tb.expected[15],
            comma_align_tb.expected[14:11], comma_align_tb.expected[10], comma_align_tb.expected[9:0],
            comma_align_tb.locked, comma_align_tb.align_phase, comma_align_tb.aligned_valid, comma_align_tb.aligned_word);
    end
endmodule
