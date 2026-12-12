`ifndef __ICARUS__
`timescale 1fs/1fs
`endif
module sticky_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    function automatic time observed_tick();
`ifdef __ICARUS__
        return $simtime();
`else
        return $time;
`endif
    endfunction
    always @(sticky_status_tb.drove) begin
        drive_tick = observed_tick();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,request=%b,clear_pending=%b", drive_tick,
            sticky_status_tb.rst_n, sticky_status_tb.request, sticky_status_tb.clear_pending);
    end
    always @(sticky_status_tb.checked_status) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|bus|status=%b|status=%b", drive_tick, observed_tick(),
            sticky_status_tb.scene, sticky_status_tb.expected, sticky_status_tb.status);
    end
endmodule
