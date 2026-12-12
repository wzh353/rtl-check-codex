`ifdef __ICARUS__
`define GAP_TICK $simtime()
`else
`timescale 1fs/1fs
`define GAP_TICK $time
`endif
module xgmii_gap_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(xgmii_gap_tb.driven) begin
        drive_tick=`GAP_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_rxd=%b,s_rxc=%b",
                 drive_tick,xgmii_gap_tb.rst_n,xgmii_gap_tb.s_valid,xgmii_gap_tb.s_rxd,xgmii_gap_tb.s_rxc);
    end
    always @(xgmii_gap_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|wire|s_ready=%b|s_ready=%b",
                 drive_tick,`GAP_TICK,xgmii_gap_tb.scene,xgmii_gap_tb.expected_ready,xgmii_gap_tb.s_ready);
endmodule
`undef GAP_TICK
