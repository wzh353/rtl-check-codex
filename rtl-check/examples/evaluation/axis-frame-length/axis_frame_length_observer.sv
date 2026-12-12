`ifdef __ICARUS__
`define FRAME_LENGTH_TICK $simtime()
`else
`timescale 1fs/1fs
`define FRAME_LENGTH_TICK $time
`endif

module axis_frame_length_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    always @(axis_frame_length_tb.driven) begin
        drive_tick=`FRAME_LENGTH_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_last=%b,s_keep=%b,m_ready=%b",
                 drive_tick,axis_frame_length_tb.rst_n,axis_frame_length_tb.s_valid,
                 axis_frame_length_tb.s_last,axis_frame_length_tb.s_keep,axis_frame_length_tb.m_ready);
    end

    always @(axis_frame_length_tb.checked_control)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drive_tick,`FRAME_LENGTH_TICK,axis_frame_length_tb.scene,
                 axis_frame_length_tb.expect_ready,axis_frame_length_tb.expect_valid,
                 axis_frame_length_tb.s_ready,axis_frame_length_tb.m_valid);

    always @(axis_frame_length_tb.checked_result)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|length|m_length=%b,m_overflow=%b|m_length=%b,m_overflow=%b",
                 drive_tick,`FRAME_LENGTH_TICK,axis_frame_length_tb.scene,
                 axis_frame_length_tb.expect_length,axis_frame_length_tb.expect_overflow,
                 axis_frame_length_tb.m_length,axis_frame_length_tb.m_overflow);
endmodule
`undef FRAME_LENGTH_TICK
