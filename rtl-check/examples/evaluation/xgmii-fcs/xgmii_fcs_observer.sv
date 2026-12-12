`ifdef __ICARUS__
`define FCS_TICK $simtime()
`else
`timescale 1fs/1fs
`define FCS_TICK $time
`endif
module xgmii_fcs_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");

    always @(xgmii_fcs_tb.driven) begin
        drove_at=`FCS_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,m_ready=%b,s_rxd=%b,s_rxc=%b",
                 drove_at,xgmii_fcs_tb.rst_n,xgmii_fcs_tb.s_valid,
                 xgmii_fcs_tb.m_ready,xgmii_fcs_tb.s_rxd,
                 xgmii_fcs_tb.s_rxc);
    end
    always @(xgmii_fcs_tb.checked_flow)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drove_at,`FCS_TICK,xgmii_fcs_tb.scene,
                 xgmii_fcs_tb.expected_flow[1],xgmii_fcs_tb.expected_flow[0],
                 xgmii_fcs_tb.s_ready,xgmii_fcs_tb.m_valid);
    always @(xgmii_fcs_tb.checked_verdict)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|verdict|m_good=%b,m_terminated=%b,m_error=%b,m_length=%b,m_start_lane=%b,m_end_lane=%b,m_seen_fcs=%b,m_computed_fcs=%b|m_good=%b,m_terminated=%b,m_error=%b,m_length=%b,m_start_lane=%b,m_end_lane=%b,m_seen_fcs=%b,m_computed_fcs=%b",
                 drove_at,`FCS_TICK,xgmii_fcs_tb.scene,
                 xgmii_fcs_tb.expected_verdict[90],xgmii_fcs_tb.expected_verdict[89],
                 xgmii_fcs_tb.expected_verdict[88:86],xgmii_fcs_tb.expected_verdict[85:70],
                 xgmii_fcs_tb.expected_verdict[69:67],xgmii_fcs_tb.expected_verdict[66:64],
                 xgmii_fcs_tb.expected_verdict[63:32],xgmii_fcs_tb.expected_verdict[31:0],
                 xgmii_fcs_tb.m_good,xgmii_fcs_tb.m_terminated,
                 xgmii_fcs_tb.m_error,xgmii_fcs_tb.m_length,
                 xgmii_fcs_tb.m_start_lane,xgmii_fcs_tb.m_end_lane,
                 xgmii_fcs_tb.m_seen_fcs,xgmii_fcs_tb.m_computed_fcs);
endmodule
`undef FCS_TICK
