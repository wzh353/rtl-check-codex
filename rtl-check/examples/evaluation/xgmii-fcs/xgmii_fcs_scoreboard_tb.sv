`timescale 1ns/1ps
module xgmii_fcs_scoreboard_tb #(parameter integer RUN=0);
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,s_valid=0,m_ready=1;
    logic [63:0] s_rxd=0;
    logic [7:0] s_rxc=0;
    wire s_ready,m_valid,m_good,m_terminated;
    wire [2:0] m_error,m_start_lane,m_end_lane;
    wire [15:0] m_length;
    wire [31:0] m_seen_fcs,m_computed_fcs;
    xgmii_frame_check64 dut(.*);

    `include "xgmii_wire_vectors.svh"

    integer checks=0;

    function automatic [31:0] reference_octet(input logic [31:0] state,input logic [7:0] octet);
        logic [7:0] reflected;
        logic [31:0] work;
        for (integer i=0;i<8;i++) reflected[7-i]=octet[i];
        work=state^{reflected,24'b0};
        for (integer i=0;i<8;i++)
            work=(work << 1) ^ (work[31] ? 32'h04c11db7 : 32'd0);
        return work;
    endfunction

    function automatic [31:0] finish_reference(input logic [31:0] state);
        for (integer i=0;i<32;i++) finish_reference[i]=~state[31-i];
    endfunction

    function automatic [31:0] reference_body(input integer length,input logic [7:0] salt,
                                            input integer skip=-1);
        logic [31:0] state;
        state='1;
        for (integer i=0;i<length;i++)
            if (i!=skip) state=reference_octet(state,body_byte(i,salt));
        return finish_reference(state);
    endfunction

    task automatic submit(input string label,input integer start_lane,end_lane,length,
                          input logic [2:0] reason,input logic [31:0] seen,computed,
                          input logic terminated=1,input logic unknown_computed=0);
        for (integer i=0;i<word_count;i++) begin
            @(negedge clk);
            s_valid=1;
            s_rxd=wire_words[i];
            s_rxc=wire_controls[i];
            @(posedge clk);
            if (s_ready !== 1'b1) $fatal(1,"Independent %s did not accept word %0d",label,i);
            #1;
            if (i+1<word_count && m_valid !== 1'b0) $fatal(1,"Independent %s ended before its last word",label);
        end
        if ({m_valid,m_good,m_terminated,m_error,m_start_lane,m_end_lane,m_length,m_seen_fcs} !==
            {1'b1,(reason==0),terminated,reason,3'(start_lane),3'(end_lane),16'(length),seen} ||
            (unknown_computed ? !$isunknown(m_computed_fcs) : m_computed_fcs !== computed))
            $fatal(1,"Independent %s expected error=%0d start=%0d end=%0d length=%0d seen=%h calc=%h actual valid=%b good=%b term=%b error=%0d start=%0d end=%0d length=%0d seen=%h calc=%h",
                   label,reason,start_lane,end_lane,length,seen,computed,m_valid,m_good,m_terminated,m_error,m_start_lane,m_end_lane,m_length,m_seen_fcs,m_computed_fcs);
        checks++;
        @(negedge clk);
        s_valid=0;
        @(posedge clk);
        #1;
        if (m_valid !== 1'b0 || m_good !== 1'b0) $fatal(1,"Independent %s verdict did not retire",label);
    endtask

    task automatic legal_layouts;
        logic [31:0] state,fcs;
        logic [7:0] end_mask[0:1];
        integer split;
        state='1;
        for (integer i=1;i<=9;i++) state=reference_octet(state,8'h30+8'(i));
        if (finish_reference(state)!==32'hcbf43926) $fatal(1,"Independent standard CRC check vector is wrong");
        end_mask[0]=0;
        end_mask[1]=0;
        split=0;
        for (integer group=0;group<2;group++)
            for (integer length=60;length<=75;length++) begin
                fcs=reference_body(length,8'h83);
                frame_words(4*group,length,8'h83,fcs);
                submit("legal lane matrix",4*group,(4*group+length+4)%8,length,0,fcs,fcs);
                end_mask[group][(4*group+length+4)%8]=1;
                if ((4*group+length)%8>=5) split++;
            end
        if (checks!=32 || end_mask[0]!=8'hff || end_mask[1]!=8'hff || split!=12)
            $fatal(1,"Incorrect legal lane coverage");
        $display("XGMII_LAYOUT start0=16 start4=16 end_mask0=ff end_mask4=ff split_fcs=12 checks=32");
    endtask

    task automatic errors;
        logic [31:0] fcs,wrong;
        for (integer length=60;length<68;length++) begin
            fcs=reference_body(length,8'h6d);
            for (integer bit_index=0;bit_index<32;bit_index++) begin
                wrong=fcs^(32'b1<<bit_index);
                frame_words(0,length,8'h6d,wrong);
                submit($sformatf("FCS bit error length=%0d bit=%0d",length,bit_index),0,(length+4)%8,length,5,wrong,fcs);
            end
        end

        fcs=reference_body(60,8'h47);
        for (integer index=0;index<7;index++) begin
            frame_words(4,60,8'h47,fcs,-1,-1,index);
            submit($sformatf("preamble symbol %0d",index),4,4,60,2,fcs,fcs);
        end
        for (integer lane=0;lane<8;lane++)
            if (lane!=0 && lane!=4) begin
                frame_words(lane,60,8'h47,fcs);
                submit($sformatf("misaligned Start lane %0d",lane),lane,lane,60,1,fcs,fcs);
            end
        frame_words(4,60,8'h47,fcs);
        put_octet(0,0,8'h07);
        submit("lane-four Start preceded by non-idle",4,4,60,1,fcs,fcs);

        for (integer lane=0;lane<8;lane++) begin
            frame_words(0,60,8'h47,fcs,-1,lane);
            submit($sformatf("controlled Error lane %0d",lane),0,1,60,3,fcs,fcs);
        end
        frame_words(0,60,8'h47,fcs);
        put_octet(72,1,8'h07);
        submit("Idle abort without Terminate",0,0,60,3,fcs,fcs,0);
        fcs=reference_body(61,8'h4a);
        frame_words(0,61,8'h4a,fcs);
        put_octet(74,0,8'h07);
        submit("non-idle lane after Terminate",0,1,61,3,fcs,fcs);
        if (checks!=280) $fatal(1,"Incorrect error campaign coverage: %0d",checks);
        $display("XGMII_ERRORS fcs_bits=256 preamble=7 starts=7 error_symbols=8 boundaries=2 checks=280");
    endtask

    task automatic boundaries;
        logic [31:0] fcs,unknown_seen;
        fcs=reference_body(60,8'hc1);
        frame_words(0,60,8'hc1,fcs);
        unknown_seen={fcs[31:8],8'hz3};
        put_octet(68,0,8'hz3);
        submit("unknown received FCS",0,0,60,5,unknown_seen,fcs);

        frame_words(0,60,8'hc1,fcs);
        put_octet(18,0,8'hx1);
        submit("unknown data contaminates CRC",0,0,60,5,fcs,0,1,1);
        frame_words(0,60,8'hc1,fcs);
        put_octet(18,1'bz,8'h55);
        submit("unknown control classification",0,0,59,3,fcs,reference_body(60,8'hc1,10));
        frame_words(0,60,8'hc1,fcs);
        put_octet(1,0,8'h5x);
        submit("unknown preamble",0,0,60,2,fcs,fcs);

        frame_words(0,0,0,0);
        wire_words[1]=64'h0707070707fd3412;
        wire_controls[1]=8'hfc;
        submit("FCS underflow with less than four data octets",0,2,0,4,0,0);
        fcs=reference_body(59,8'hc1);
        frame_words(4,59,8'hc1,fcs);
        submit("below minimum with matching FCS",4,3,59,4,fcs,fcs);
        fcs=reference_body(1518,8'hc1);
        frame_words(0,1518,8'hc1,fcs);
        submit("maximum length",0,2,1518,0,fcs,fcs);
        fcs=reference_body(1519,8'hc1);
        frame_words(4,1519,8'hc1,fcs);
        submit("above maximum with matching FCS",4,7,1519,4,fcs,fcs);
        fcs=reference_body(65532,8'hc1);
        frame_words(0,65532,8'hc1,fcs);
        submit("saturated length cannot wrap into the accepted range",0,0,65531,4,fcs,fcs);

        fcs=reference_body(60,8'hc1);
        frame_words(4,60,8'hc1,fcs);
        for (integer i=0;i<2;i++) begin
            @(negedge clk);
            s_valid=1;
            s_rxd=wire_words[i];
            s_rxc=wire_controls[i];
            @(posedge clk);
            #1;
            if (m_valid !== 1'b0) $fatal(1,"A partial frame produced a verdict");
        end
        @(negedge clk); rst_n=0; s_valid=0;
        @(negedge clk); rst_n=1;
        frame_words(0,60,8'hc1,fcs);
        submit("fresh frame after partial frame reset",0,0,60,0,fcs,fcs);
        if (checks!=10) $fatal(1,"Incorrect boundary coverage: %0d",checks);
        $display("XGMII_BOUNDARY four_state=4 lengths=5 partial_reset=1 checks=10");
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n=1;
        case (RUN)
            0: legal_layouts();
            1: errors();
            2: boundaries();
            default: $fatal(1,"Unsupported scoreboard run %0d",RUN);
        endcase
        $display("XGMII_FCS_SCOREBOARD_PASS");
        $finish;
    end
endmodule
