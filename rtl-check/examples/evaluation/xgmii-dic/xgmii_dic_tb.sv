`timescale 1ns/1ps
module xgmii_dic_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end

    logic rst_n=0,s_valid=0;
    logic [10:0] s_length=0;
    logic [7:0] s_seed=0;
    wire s_ready;
    wire [63:0] m_txd;
    wire [7:0] m_txc;
    wire [1:0] m_deficit;
    xgmii_dic_source dut(.*);

    `include "xgmii_tx_reference.svh"

    localparam integer WORD_COUNT=86;
    logic [63:0] plan_data[0:WORD_COUNT-1];
    logic [7:0] plan_ctrl[0:WORD_COUNT-1];
    logic [1:0] plan_debt[0:WORD_COUNT-1];
    event driven,checked;
    reg [8*90-1:0] scene;
    logic [63:0] expected_data;
    logic [7:0] expected_ctrl;
    logic [1:0] expected_debt;
    integer sent=0;

    task automatic lane(input integer position,input logic control_bit,input logic [7:0] data_byte);
        plan_ctrl[position/8][position%8]=control_bit;
        plan_data[position/8][8*(position%8)+:8]=data_byte;
    endtask

    task automatic frame(input integer position,input integer octets,input logic [7:0] seed);
        logic [31:0] fcs;
        fcs=reference_fcs(octets,seed);
        lane(position,1,8'hfb);
        for (integer offset=1;offset<7;offset++) lane(position+offset,0,8'h55);
        lane(position+7,0,8'hd5);
        for (integer offset=0;offset<octets;offset++) lane(position+8+offset,0,seed+8'(offset));
        for (integer offset=0;offset<4;offset++) lane(position+8+octets+offset,0,fcs[8*offset+:8]);
        lane(position+12+octets,1,8'hfd);
    endtask

    initial begin
        for (integer w=0;w<WORD_COUNT;w++) begin
            plan_ctrl[w]=8'hff;
            plan_data[w]=64'h0707070707070707;
            if (w<13) plan_debt[w]=0;
            else if (w<24) plan_debt[w]=3;
            else if (w<35) plan_debt[w]=2;
            else if (w<46) plan_debt[w]=1;
            else if (w<57) plan_debt[w]=0;
            else if (w<68) plan_debt[w]=3;
            else plan_debt[w]=0;
        end
        frame(24,63,8'h10);
        frame(108,63,8'h11);
        frame(196,63,8'h12);
        frame(284,63,8'h13);
        frame(372,63,8'h14);
        frame(456,63,8'h15);
        frame(592,60,8'h16);

        for (integer w=0;w<WORD_COUNT;w++) begin
            @(negedge clk);
            rst_n=w!=0;
            s_valid=rst_n && (sent<6 || (sent==6 && w>=72));
            s_length=sent==6 ? 11'd60 : 11'd63;
            s_seed=8'h10+8'(sent);
            case (w)
                0: scene="Reset the transmitter";
                3: scene="First Start on lane zero";
                11: scene="Emit the first frame FCS in wire byte order";
                12: scene="First Terminate on lane three";
                13: scene="Second Start borrows three idle slots";
                22: scene="Second Terminate on lane seven";
                24: scene="Third Start repays one idle slot";
                35: scene="Fourth Start repays the next idle slot";
                46: scene="Fifth Start clears the carried deficit";
                57: scene="Sixth Start borrows three idle slots again";
                68: scene="An empty descriptor slot clears the deficit";
                74: scene="Start after source idle uses a fresh deficit";
                default: scene="Transmit planned XGMII word";
            endcase
            expected_data=plan_data[w];
            expected_ctrl=plan_ctrl[w];
            expected_debt=plan_debt[w];
            ->driven;
            @(posedge clk);
            if (s_valid && s_ready) sent++;
            if ({m_txc,m_txd,m_deficit} !== {expected_ctrl,expected_data,expected_debt})
                $fatal(1,"%0s expected ctrl=%h data=%h deficit=%0d actual ctrl=%h data=%h deficit=%0d",
                       scene,expected_ctrl,expected_data,expected_debt,m_txc,m_txd,m_deficit);
            ->checked;
        end
        if (sent!=7) $fatal(1,"Expected seven descriptor transfers, got %0d",sent);
        @(negedge clk);
        $display("XGMII_DIC_PASS words=86 frames=7");
        $finish;
    end
endmodule
