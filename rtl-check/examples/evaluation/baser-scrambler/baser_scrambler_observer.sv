`ifdef __ICARUS__
`define SCRAMBLER_TICK $simtime()
`else
`timescale 1fs/1fs
`define SCRAMBLER_TICK $time
`endif
module baser_scrambler_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(baser_scrambler_tb.driven) begin
        drove_at=`SCRAMBLER_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_header=%b,s_payload=%b,m_ready=%b,inject_enable=%b",
                 drove_at,baser_scrambler_tb.rst_n,baser_scrambler_tb.s_valid,baser_scrambler_tb.s_header,
                 baser_scrambler_tb.s_payload,baser_scrambler_tb.m_ready,baser_scrambler_tb.inject_enable);
    end
    always @(baser_scrambler_tb.checked_control)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|s_ready=%b,link_valid=%b,link_ready=%b,m_valid=%b|s_ready=%b,link_valid=%b,link_ready=%b,m_valid=%b",
                 drove_at,`SCRAMBLER_TICK,baser_scrambler_tb.scene,baser_scrambler_tb.expected_control[3],baser_scrambler_tb.expected_control[2],
                 baser_scrambler_tb.expected_control[1],baser_scrambler_tb.expected_control[0],baser_scrambler_tb.s_ready,
                 baser_scrambler_tb.link_valid,baser_scrambler_tb.link_ready,baser_scrambler_tb.m_valid);
    always @(baser_scrambler_tb.checked_link)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|link|link_header=%b,link_payload=%b,wire_payload=%b,error_mask=%b|link_header=%b,link_payload=%b,wire_payload=%b,error_mask=%b",
                 drove_at,`SCRAMBLER_TICK,baser_scrambler_tb.scene,baser_scrambler_tb.expected_link[65:64],baser_scrambler_tb.expected_link[63:0],
                 baser_scrambler_tb.expected_wire,baser_scrambler_tb.expected_error,baser_scrambler_tb.link_header,
                 baser_scrambler_tb.link_payload,baser_scrambler_tb.wire_payload,baser_scrambler_tb.error_mask);
    always @(baser_scrambler_tb.checked_delivery)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|delivery|m_header=%b,m_payload=%b|m_header=%b,m_payload=%b",
                 drove_at,`SCRAMBLER_TICK,baser_scrambler_tb.scene,baser_scrambler_tb.expected_delivery[65:64],baser_scrambler_tb.expected_delivery[63:0],
                 baser_scrambler_tb.m_header,baser_scrambler_tb.m_payload);
endmodule
`undef SCRAMBLER_TICK
