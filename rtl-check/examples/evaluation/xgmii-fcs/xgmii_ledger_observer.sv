`ifdef __ICARUS__
`define LEDGER_TICK $simtime()
`else
`timescale 1fs/1fs
`define LEDGER_TICK $time
`endif
module xgmii_ledger_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(xgmii_ledger_tb.driven) begin
        drove_at=`LEDGER_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,m_ready=%b,s_rxd=%b,s_rxc=%b",
                 drove_at,xgmii_ledger_tb.rst_n,xgmii_ledger_tb.s_valid,xgmii_ledger_tb.m_ready,
                 xgmii_ledger_tb.s_rxd,xgmii_ledger_tb.s_rxc);
    end
    always @(xgmii_ledger_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drove_at,`LEDGER_TICK,xgmii_ledger_tb.scene,xgmii_ledger_tb.expected_flow[1],
                 xgmii_ledger_tb.expected_flow[0],xgmii_ledger_tb.s_ready,xgmii_ledger_tb.m_valid);
endmodule
`undef LEDGER_TICK
