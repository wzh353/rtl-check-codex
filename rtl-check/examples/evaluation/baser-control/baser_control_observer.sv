`ifdef __ICARUS__
`define CONTROL_TICK $simtime()
`else
`timescale 1fs/1fs
`define CONTROL_TICK $time
`endif
module baser_control_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");

    always @(baser_control_tb.driven) begin
        drove_at=`CONTROL_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_header=%b,s_payload=%b,m_ready=%b",
                 drove_at,baser_control_tb.rst_n,baser_control_tb.s_valid,baser_control_tb.s_header,
                 baser_control_tb.s_payload,baser_control_tb.m_ready);
    end
    always @(baser_control_tb.checked_flow)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drove_at,`CONTROL_TICK,baser_control_tb.scene,baser_control_tb.expected_flow[1],
                 baser_control_tb.expected_flow[0],baser_control_tb.s_ready,baser_control_tb.m_valid);
    always @(baser_control_tb.checked_word)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|word|m_error=%b,m_bad_block=%b,m_rxc=%b,m_rxd=%b|m_error=%b,m_bad_block=%b,m_rxc=%b,m_rxd=%b",
                 drove_at,`CONTROL_TICK,baser_control_tb.scene,baser_control_tb.expected_error,(baser_control_tb.expected_error!=0),
                 baser_control_tb.expected_rxc,baser_control_tb.expected_rxd,baser_control_tb.m_error,
                 baser_control_tb.m_bad_block,baser_control_tb.m_rxc,baser_control_tb.m_rxd);
endmodule
`undef CONTROL_TICK
