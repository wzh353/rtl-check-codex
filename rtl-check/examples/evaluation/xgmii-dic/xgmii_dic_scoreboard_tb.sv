`timescale 1ns/1ps
module xgmii_dic_scoreboard_tb #(
    parameter bit ENABLE_DIC=1,
    parameter bit RESET_PRELUDE=0
);
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,s_valid=0;
    logic [10:0] s_length=0;
    logic [7:0] s_seed=0;
    wire s_ready;
    wire [63:0] m_txd;
    wire [7:0] m_txc;
    wire [1:0] m_deficit;
    xgmii_dic_source #(.ENABLE_DIC(ENABLE_DIC)) dut(.*);
    `include "xgmii_tx_reference.svh"

    localparam integer FRAMES=160;
    integer lengths[0:FRAMES-1];
    integer sent=0,received=0,prior_end=-1,body_length=0,offset=0;
    integer debt=0,min_gap=100,max_gap=0,gap_sum=0,gaps=0;
    logic [7:0] start_lanes=0,end_lanes=0,seed;
    logic [3:0] deficit_states=0;
    logic [31:0] end_lane_by_debt=0,expected_fcs;
    bit active=0;

    function automatic [7:0] descriptor_seed(input integer index);
        descriptor_seed=8'hfe+8'(37*index);
    endfunction

    task automatic reset_active_and_pending;
        @(negedge clk); rst_n=1; s_valid=1; s_length=63; s_seed=8'h90;
        @(posedge clk); if (s_ready!==1'b1) $fatal(1,"Independent reset prelude first descriptor was not accepted");
        @(negedge clk); s_seed=8'ha0;
        @(posedge clk); if (s_ready!==1'b1) $fatal(1,"Independent reset prelude pending descriptor was not accepted");
        #1;
        if (m_txc[0]!==1'b1 || m_txd[7:0]!==8'hfb) $fatal(1,"Independent reset prelude did not start the first descriptor");
        @(negedge clk); rst_n=0; s_valid=0;
        @(posedge clk);
        #1;
        if (s_ready!==1'b0 || {m_txc,m_txd,m_deficit}!=={8'hff,{8{8'h07}},2'd0})
            $fatal(1,"Independent reset prelude did not clear active and pending frame state");
    endtask

    task automatic receive_word(input integer word_slot);
        integer position,gap,next_debt;
        logic [7:0] octet,expected;
        logic control_bit;
        for (integer lane=0;lane<8;lane++) begin
            position=word_slot+lane;
            octet=m_txd[8*lane+:8];
            control_bit=m_txc[lane];
            if (!active) begin
                if (control_bit===1 && octet===8'hfb) begin
                    if (received>=FRAMES || received>=sent || (lane!=0 && lane!=4))
                        $fatal(1,"Independent unexpected Start frame=%0d sent=%0d lane=%0d",received,sent,lane);
                    if (prior_end>=0) begin
                        gap=position-prior_end;
                        next_debt=ENABLE_DIC ? debt+12-gap : 0;
                        if (gap<9 || gap>15 || next_debt<0 || next_debt>3 || (!ENABLE_DIC && gap<12))
                            $fatal(1,"Independent bad gap frame=%0d end_lane=%0d start_lane=%0d gap=%0d debt=%0d next=%0d",
                                   received,prior_end%8,lane,gap,debt,next_debt);
                        end_lane_by_debt[8*debt+prior_end%8]=1;
                        debt=next_debt;
                        gaps++;
                        gap_sum+=gap;
                        if (gap<min_gap) min_gap=gap;
                        if (gap>max_gap) max_gap=gap;
                    end
                    if (m_deficit !== 2'(debt))
                        $fatal(1,"Independent wrong reported deficit frame=%0d expected=%0d actual=%0d",received,debt,m_deficit);
                    deficit_states[debt]=1;
                    start_lanes[lane]=1;
                    active=1;
                    offset=0;
                    body_length=lengths[received];
                    seed=descriptor_seed(received);
                    expected_fcs=reference_fcs(body_length,seed);
                end else if (control_bit!==1 || octet!==8'h07) begin
                    $fatal(1,"Independent non-Idle outside frame=%0d position=%0d byte=%h ctrl=%b",received,position,octet,control_bit);
                end
            end else if (offset==11+body_length) begin
                if (control_bit!==1 || octet!==8'hfd)
                    $fatal(1,"Independent missing Terminate frame=%0d lane=%0d byte=%h ctrl=%b",received,lane,octet,control_bit);
                end_lanes[lane]=1;
                prior_end=position;
                received++;
                active=0;
            end else begin
                if (offset<6) expected=8'h55;
                else if (offset==6) expected=8'hd5;
                else if (offset<7+body_length) expected=seed+8'(offset-7);
                else expected=expected_fcs[8*(offset-7-body_length)+:8];
                if (control_bit!==0 || octet!==expected)
                    $fatal(1,"Independent frame byte mismatch frame=%0d offset=%0d length=%0d expected=%h actual=%h ctrl=%b",
                           received,offset,body_length,expected,octet,control_bit);
                offset++;
            end
        end
    endtask

    initial begin : run_burst
        reg [31:0] generator;
        generator=32'h1d0f1c67;
        for (integer frame_id=0;frame_id<FRAMES;frame_id++) begin
            generator=32'd1664525*generator+32'd1013904223;
            lengths[frame_id]=60+int'(generator[23:19]);
        end
        lengths[0]=0;
        lengths[1]=1;
        lengths[2]=2047;
        repeat (2) @(negedge clk);
        if (RESET_PRELUDE) reset_active_and_pending();

        for (integer w=0;w<6000 && received<FRAMES;w++) begin
            @(negedge clk);
            rst_n=1;
            s_valid=sent<FRAMES;
            if (s_valid) begin
                s_length=11'(lengths[sent]);
                s_seed=descriptor_seed(sent);
            end
            @(posedge clk);
            if (s_valid && s_ready) sent++;
            receive_word(w*8);
        end
        if (sent!=FRAMES || received!=FRAMES || active || gaps!=FRAMES-1 ||
            start_lanes!==8'h11 || end_lanes!==8'hff || max_gap!=15 ||
            (ENABLE_DIC && (gap_sum!=12*gaps-debt || min_gap!=9 || deficit_states!==4'hf || end_lane_by_debt!==32'hffffffff)) ||
            (!ENABLE_DIC && (min_gap!=12 || deficit_states!==4'h1 || end_lane_by_debt!==32'h000000ff)))
            $fatal(1,"Independent incomplete coverage sent=%0d received=%0d sum=%0d debt=%0d states=%h pairs=%h",
                   sent,received,gap_sum,debt,deficit_states,end_lane_by_debt);
        repeat (2) begin
            @(negedge clk); s_valid=0;
            @(posedge clk);
            if ({m_txc,m_txd}!=={8'hff,{8{8'h07}}}) $fatal(1,"Independent burst left a stale descriptor");
        end
        $display("DIC_BURST enabled=%0d reset=%0d frames=%0d gaps=%0d sum=%0d min=%0d max=%0d final_debt=%0d start=%h end=%h debts=%h states=%h",
                 ENABLE_DIC,RESET_PRELUDE,received,gaps,gap_sum,min_gap,max_gap,debt,start_lanes,end_lanes,deficit_states,end_lane_by_debt);
        $display("XGMII_DIC_SCOREBOARD_PASS");
        $finish;
    end
endmodule
