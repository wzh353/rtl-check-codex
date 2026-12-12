`ifdef __ICARUS__
`define FRAME_CDC_TICK $simtime()
`else
`timescale 1fs/1fs
`define FRAME_CDC_TICK $time
`endif
module axis_frame_cdc_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    always @(axis_frame_cdc_tb.driven) begin
        drive_tick=`FRAME_CDC_TICK;
        $display("RTL_WAVE_DRIVE|%0d|s_rst_n=%b,m_rst_n=%b,s_valid=%b,s_last=%b,s_bad=%b,s_data=%b,m_ready=%b",
                 drive_tick,axis_frame_cdc_tb.s_rst_n,axis_frame_cdc_tb.m_rst_n,axis_frame_cdc_tb.s_valid,
                 axis_frame_cdc_tb.s_last,axis_frame_cdc_tb.s_bad,axis_frame_cdc_tb.s_data,axis_frame_cdc_tb.m_ready);
    end

    always @(axis_frame_cdc_tb.source_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|source|s_ready=%b|s_ready=%b",
                 drive_tick,`FRAME_CDC_TICK,axis_frame_cdc_tb.scene,axis_frame_cdc_tb.expect_ready,axis_frame_cdc_tb.s_ready);

    always @(axis_frame_cdc_tb.sink_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|sink|m_valid=%b|m_valid=%b",
                 drive_tick,`FRAME_CDC_TICK,axis_frame_cdc_tb.scene,axis_frame_cdc_tb.expect_valid,axis_frame_cdc_tb.m_valid);

    always @(axis_frame_cdc_tb.payload_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|payload|m_last=%b,m_data=%b|m_last=%b,m_data=%b",
                 drive_tick,`FRAME_CDC_TICK,axis_frame_cdc_tb.scene,axis_frame_cdc_tb.expect_last,axis_frame_cdc_tb.expect_data,
                 axis_frame_cdc_tb.m_last,axis_frame_cdc_tb.m_data);
endmodule
`undef FRAME_CDC_TICK
