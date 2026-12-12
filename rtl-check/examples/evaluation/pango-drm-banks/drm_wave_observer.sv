`ifdef __ICARUS__
`define DRM_TICK $simtime()
`else
`timescale 1fs/1fs
`define DRM_TICK $time
`endif

module drm_wave_observer;
    time drive_tick;
    integer recorded = 0;

    initial $display("RTL_WAVE_SEED|none");
    always @(negedge drm_pair_tb.clk) begin
        drive_tick = `DRM_TICK;
        $strobe("RTL_WAVE_DRIVE|%0d|wr_en=%b,rd_en=%b,wr_addr=%b,rd_addr=%b,left_in=%b,right_in=%b",
            drive_tick, drm_pair_tb.wr_en, drm_pair_tb.rd_en, drm_pair_tb.wr_addr, drm_pair_tb.rd_addr,
            drm_pair_tb.left_in, drm_pair_tb.right_in);
    end

    function automatic void record_sample();
        if (drm_pair_tb.samples > recorded) begin
            recorded = drm_pair_tb.samples;
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|memory|left_out=%b,right_out=%b|left_out=%b,right_out=%b",
                drive_tick, `DRM_TICK, drm_pair_tb.scenario, drm_pair_tb.expected_left, drm_pair_tb.expected_right,
                drm_pair_tb.left_out, drm_pair_tb.right_out);
        end
    endfunction

    always @(drm_pair_tb.samples) record_sample();
    final record_sample();
endmodule
`undef DRM_TICK
