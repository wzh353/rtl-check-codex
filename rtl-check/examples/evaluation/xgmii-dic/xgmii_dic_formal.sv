module xgmii_dic_formal(
    input wire clk,rst_n,s_valid,
    input wire [10:0] s_length,
    input wire [7:0] s_seed,
    output wire s_ready,
    output wire [63:0] m_txd,
    output wire [7:0] m_txc,
    output wire [1:0] m_deficit
);
    xgmii_dic_source dut(.*);

    reg [3:0] phase=0;
    reg stalled=0;
    reg [7:0] seed_while_stalled;
    always @(posedge clk) begin
        if (phase<11) phase<=phase+4'd1;
        stalled<=rst_n && s_valid && !s_ready;
        seed_while_stalled<=s_seed;
    end

    wire lane_zero_start=m_txc==8'h01 && m_txd[7:0]==8'hfb;
    wire lane_four_start=m_txc==8'h1f && m_txd[39:32]==8'hfb;
    always @* begin
        assume (rst_n==(phase!=0) && s_valid==rst_n && s_length==3);
        if (stalled) assume (s_seed==seed_while_stalled);
        if (phase==2 || phase==5 || phase==8) accepts_replacement: assert (s_ready);
        if (phase==3) first_start: assert (lane_zero_start && m_deficit==0);
        if (phase==4) first_end: assert (m_txc==8'h80 && m_txd[63:56]==8'hfd);
        if (phase==6) first_short_gap: assert (lane_zero_start && m_deficit==3);
        if (phase==9) second_gap_repays: assert (lane_four_start && m_deficit==2);
        short_gap: cover (phase==6 && lane_zero_start && m_deficit==3);
        repayment: cover (phase==9 && lane_four_start && m_deficit==2);
    end
endmodule
