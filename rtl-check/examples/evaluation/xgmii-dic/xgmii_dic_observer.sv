`ifdef __ICARUS__
`define DIC_TICK $simtime()
`else
`timescale 1fs/1fs
`define DIC_TICK $time
`endif
module xgmii_dic_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(xgmii_dic_tb.driven) begin
        drove_at=`DIC_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_length=%b,s_seed=%b",
                 drove_at,xgmii_dic_tb.rst_n,xgmii_dic_tb.s_valid,xgmii_dic_tb.s_length,xgmii_dic_tb.s_seed);
    end
    always @(xgmii_dic_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|wire|m_txd=%b,m_txc=%b,m_deficit=%b|m_txd=%b,m_txc=%b,m_deficit=%b",
                 drove_at,`DIC_TICK,xgmii_dic_tb.scene,xgmii_dic_tb.expected_data,xgmii_dic_tb.expected_ctrl,xgmii_dic_tb.expected_debt,
                 xgmii_dic_tb.m_txd,xgmii_dic_tb.m_txc,xgmii_dic_tb.m_deficit);
endmodule
`undef DIC_TICK
