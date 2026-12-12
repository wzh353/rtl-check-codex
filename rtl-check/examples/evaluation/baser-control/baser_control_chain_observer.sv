`ifdef __ICARUS__
`define CHAIN_TICK $simtime()
`else
`timescale 1fs/1fs
`define CHAIN_TICK $time
`endif
module baser_control_chain_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(baser_control_chain_tb.driven) begin
        drove_at=`CHAIN_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_header=%b,s_payload=%b,m_ready=%b,inject=%b",
                 drove_at,baser_control_chain_tb.rst_n,baser_control_chain_tb.s_valid,
                 baser_control_chain_tb.s_header,baser_control_chain_tb.s_payload,
                 baser_control_chain_tb.m_ready,baser_control_chain_tb.inject);
    end
    always @(baser_control_chain_tb.checked_flow)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|s_ready=%b,link_valid=%b,link_ready=%b,raw_valid=%b,raw_ready=%b,m_valid=%b|s_ready=%b,link_valid=%b,link_ready=%b,raw_valid=%b,raw_ready=%b,m_valid=%b",
                 drove_at,`CHAIN_TICK,baser_control_chain_tb.scene,
                 baser_control_chain_tb.expected_flow[5],baser_control_chain_tb.expected_flow[4],
                 baser_control_chain_tb.expected_flow[3],baser_control_chain_tb.expected_flow[2],
                 baser_control_chain_tb.expected_flow[1],baser_control_chain_tb.expected_flow[0],
                 baser_control_chain_tb.s_ready,baser_control_chain_tb.link_valid,
                 baser_control_chain_tb.link_ready,baser_control_chain_tb.raw_valid,
                 baser_control_chain_tb.raw_ready,baser_control_chain_tb.m_valid);
    always @(baser_control_chain_tb.checked_link)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|link|link_header=%b,link_payload=%b,wire_payload=%b,error_mask=%b|link_header=%b,link_payload=%b,wire_payload=%b,error_mask=%b",
                 drove_at,`CHAIN_TICK,baser_control_chain_tb.scene,
                 baser_control_chain_tb.expected_link_header,baser_control_chain_tb.expected_link_payload,
                 baser_control_chain_tb.expected_wire_payload,baser_control_chain_tb.expected_mask,
                 baser_control_chain_tb.link_header,baser_control_chain_tb.link_payload,
                 baser_control_chain_tb.wire_payload,baser_control_chain_tb.error_mask);
    always @(baser_control_chain_tb.checked_raw)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|raw|raw_header=%b,raw_payload=%b|raw_header=%b,raw_payload=%b",
                 drove_at,`CHAIN_TICK,baser_control_chain_tb.scene,
                 baser_control_chain_tb.expected_raw_header,baser_control_chain_tb.expected_raw_payload,
                 baser_control_chain_tb.raw_header,baser_control_chain_tb.raw_payload);
    always @(baser_control_chain_tb.checked_word)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|word|m_error=%b,m_bad_block=%b,m_rxc=%b,m_rxd=%b|m_error=%b,m_bad_block=%b,m_rxc=%b,m_rxd=%b",
                 drove_at,`CHAIN_TICK,baser_control_chain_tb.scene,
                 baser_control_chain_tb.expected_error,baser_control_chain_tb.expected_bad,
                 baser_control_chain_tb.expected_rxc,baser_control_chain_tb.expected_rxd,
                 baser_control_chain_tb.m_error,baser_control_chain_tb.m_bad_block,
                 baser_control_chain_tb.m_rxc,baser_control_chain_tb.m_rxd);
endmodule
`undef CHAIN_TICK
