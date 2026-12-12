`timescale 1ns/1ps
module xgmii_gap_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end

    logic rst_n=0,s_valid=0,ready_gate=1;
    logic [63:0] s_rxd=0;
    logic [7:0] s_rxc=0;
    wire dut_ready,m_valid,m_good,m_terminated;
    wire s_ready=dut_ready & ready_gate;
    wire [2:0] m_error,m_start_lane,m_end_lane;
    wire [15:0] m_length;
    wire [31:0] m_seen_fcs,m_computed_fcs;
    xgmii_frame_check64 #(.MIN_BODY(0)) dut(
        .clk(clk),.rst_n(rst_n),.s_valid(s_valid && ready_gate === 1'b1),.s_ready(dut_ready),
        .s_rxd(s_rxd),.s_rxc(s_rxc),.m_ready(1'b1),.m_valid(m_valid),.m_good(m_good),
        .m_terminated(m_terminated),.m_error(m_error),.m_length(m_length),
        .m_start_lane(m_start_lane),.m_end_lane(m_end_lane),
        .m_seen_fcs(m_seen_fcs),.m_computed_fcs(m_computed_fcs));

    localparam [63:0] START0=64'hd5555555555555fb, END6=64'h07fdb6cc42920201, IDLE=64'h0707070707070707;
    reg [8*96-1:0] scene;
    logic expected_ready;
    integer edges=0,verdicts=0,errors=0;
    event driven,checked;

    task automatic step(input [8*96-1:0] label, input logic reset_n,valid,gate,
                        input logic [63:0] data, input logic [7:0] control);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        s_valid=valid;
        ready_gate=gate;
        s_rxd=data;
        s_rxc=control;
        expected_ready=reset_n & gate;
        ->driven;
        @(posedge clk);
        if (s_ready !== expected_ready)
            $fatal(1,"%0s expected ready %b, observed %b",scene,expected_ready,s_ready);
        ->checked;
        edges++;
        if (m_valid) begin
            verdicts++;
            if ({m_terminated,m_length,m_start_lane,m_end_lane,m_seen_fcs,m_computed_fcs} !==
                {1'b1,16'd2,3'd0,3'd6,32'hb6cc4292,32'hb6cc4292})
                $fatal(1,"Unexpected receiver verdict at edge %0d",edges);
            if ({m_good,m_error} === {1'b0,3'd3}) errors++;
            else if ({m_good,m_error} !== {1'b1,3'd0})
                $fatal(1,"Unexpected framing error %0d at edge %0d",m_error,edges);
        end
    endtask

    task automatic start_frame;
        step("Start on lane zero",1,1,1,START0,8'h01);
    endtask
    task automatic finish_frame;
        step("Terminate on lane six",1,1,1,END6,8'hc0);
    endtask

    initial begin
        step("Reset the receiver",0,0,1,IDLE,8'hff);
        start_frame(); finish_frame();
        step("Accept an all-Idle word",1,1,1,IDLE,8'hff);
        start_frame(); finish_frame();
        step("Hold the next Start during a stalled transfer",1,1,0,START0,8'h01);
        start_frame(); finish_frame();
        step("Hold the next Start with X on ready",1,1,1'bx,START0,8'h01);
        start_frame(); finish_frame();
        step("Reset between two frames",0,0,1,IDLE,8'hff);
        start_frame(); finish_frame();
        step("An X control bit hides the lane type",1,1,1,IDLE,8'b11111x11);
        start_frame(); finish_frame();
        step("A Z nibble hides the control octet",1,1,1,64'h07070707z7070707,8'hff);
        start_frame(); finish_frame();
        step("A data lane is definitely non-Idle despite X/Z data",1,1,1,64'h070707070707xz07,8'hfd);
        start_frame();
        step("An extra Start follows Terminate in the same word",1,1,1,64'hfbfdb6cc42920201,8'hc0);
        start_frame(); finish_frame();
        start_frame(); finish_frame();
        step("Accept Idle and drain the last verdict",1,1,1,IDLE,8'hff);
        if (edges!=29 || verdicts!=9 || errors!=1)
            $fatal(1,"Wrong gap exercise counts edges=%0d verdicts=%0d errors=%0d",edges,verdicts,errors);
        @(negedge clk);
        $display("XGMII_GAP_PASS edges=29 verdicts=9 errors=1");
        $finish;
    end
endmodule
