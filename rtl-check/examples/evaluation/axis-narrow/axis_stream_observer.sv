`ifdef __ICARUS__
`timescale 1ns/1ps
`define AXIS_WAVE_TICK $simtime()
`else
`timescale 1fs/1fs
`define AXIS_WAVE_TICK $time
`endif

module axis_stream_observer;
    time drove_at;
    string expected_byte;
    initial $display("RTL_WAVE_SEED|none");

    always @(axis_stream_tb.drove) begin
        drove_at = `AXIS_WAVE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_data=%b,s_keep=%b,s_last=%b,m_ready=%b",
                 drove_at,axis_stream_tb.rst_n,axis_stream_tb.s_valid,axis_stream_tb.s_data,
                 axis_stream_tb.s_keep,axis_stream_tb.s_last,axis_stream_tb.m_ready);
    end

    always @(axis_stream_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drove_at,`AXIS_WAVE_TICK,axis_stream_tb.scene,axis_stream_tb.expected_control[1],
                 axis_stream_tb.expected_control[0],axis_stream_tb.s_ready,axis_stream_tb.m_valid);
        if (axis_stream_tb.expected_control[0]) begin
            expected_byte = "????????";
            if (axis_stream_tb.expected_flags[1])
                expected_byte = $sformatf("%b",axis_stream_tb.expected_data);
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|payload|m_keep=%b,m_last=%b,m_data=%s|m_keep=%b,m_last=%b,m_data=%b",
                     drove_at,`AXIS_WAVE_TICK,axis_stream_tb.scene,axis_stream_tb.expected_flags[1],
                     axis_stream_tb.expected_flags[0],expected_byte,
                     axis_stream_tb.m_keep,axis_stream_tb.m_last,axis_stream_tb.m_data);
        end
    end
endmodule

`undef AXIS_WAVE_TICK
