`timescale 1ns/1ps
module xgmii_ledger_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end
    logic rst_n=0,s_valid=0,m_ready=0,ready_gate=1;
    logic [63:0] s_rxd=0;
    logic [7:0] s_rxc=0;
    wire dut_ready, m_valid, m_good, m_terminated;
    wire s_ready=dut_ready & ready_gate;
    wire [2:0] m_error,m_start_lane,m_end_lane;
    wire [15:0] m_length;
    wire [31:0] m_seen_fcs,m_computed_fcs;
    xgmii_frame_check64 #(.MIN_BODY(0)) dut(
        .clk(clk),.rst_n(rst_n),.s_valid(s_valid && ready_gate === 1'b1),.s_ready(dut_ready),.s_rxd(s_rxd),.s_rxc(s_rxc),
        .m_ready(m_ready),.m_valid(m_valid),.m_good(m_good),.m_terminated(m_terminated),.m_error(m_error),
        .m_start_lane(m_start_lane),.m_end_lane(m_end_lane),.m_length(m_length),.m_seen_fcs(m_seen_fcs),.m_computed_fcs(m_computed_fcs));

    event driven,checked;
    reg [8*90-1:0] scene;
    logic [1:0] expected_flow;
    integer edges=0,verdicts=0;
    localparam [63:0] START0=64'hd5555555555555fb;
    localparam [63:0] GOOD_END=64'h07fdb6cc42920201;

    task automatic step(input [8*90-1:0] label,
                        input logic reset_n,valid,ready,gate,
                        input logic [63:0] data, input logic [7:0] control,
                        input logic [1:0] flow, input logic [2:0] error_code=0);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        s_valid=valid;
        m_ready=ready;
        ready_gate=gate;
        s_rxd=data;
        s_rxc=control;
        expected_flow=flow;
        ->driven;
        @(posedge clk);
        edges++;
        if ({s_ready,m_valid} !== expected_flow)
            $fatal(1,"%0s expected flow=%b actual=%b",scene,expected_flow,{s_ready,m_valid});
        ->checked;
        if (m_valid && (m_error !== error_code || m_good !== (error_code==0)))
            $fatal(1,"%0s expected verdict reason=%0d actual=%0d good=%b",scene,error_code,m_error,m_good);
        if (m_valid && m_ready) verdicts++;
    endtask

    initial begin
        step("Reset anchors frame-to-verdict order",0,0,0,1,0,0,2'b00);
        step("Open a frame whose queued verdict will be reset",1,1,0,1,START0,8'h01,2'b10);
        step("Accept complete known FCS",1,1,0,1,GOOD_END,8'hc0,2'b10);
        step("Hold the first verdict",1,0,0,1,0,0,2'b01);
        step("Reset discards the first verdict",0,0,0,1,0,0,2'b00);
        step("Open a frame with unknown received FCS bits",1,1,1,1,START0,8'h01,2'b10);
        step("Accept FCS octet with a Z nibble",1,1,1,1,64'h07fdb6cc42z20201,8'hc0,2'b10);
        step("Deliver the bad FCS verdict with known computed CRC",1,0,1,1,0,0,2'b11,5);
        step("Open a frame with unknown body bits",1,1,1,1,START0,8'h01,2'b10);
        step("Accept body octet with an X nibble",1,1,1,1,64'h07fdb6cc429202x1,8'hc0,2'b10);
        step("Deliver the bad FCS verdict with known received CRC",1,0,1,1,0,0,2'b11,5);
        step("Open a frame that loses its control interpretation",1,1,1,1,START0,8'h01,2'b10);
        step("Accept an unknown control bit",1,1,1,1,GOOD_END,8'b11000x00,2'b10);
        step("Observe the actual verdict after the uncertain lane",1,0,1,1,0,0,2'b11,3);
        step("Open a new complete frame without a reset anchor",1,1,1,1,START0,8'h01,2'b10);
        step("Accept a known complete frame after uncertainty",1,1,1,1,GOOD_END,8'hc0,2'b10);
        step("Observe the unpaired good verdict",1,0,1,1,0,0,2'b11);
        step("Reset reanchors pairing",0,0,0,1,0,0,2'b00);
        step("Open a frame before an ambiguous handshake",1,1,1,1,START0,8'h01,2'b10);
        step("Offer a word with unknown ready",1,1,1,1'bx,GOOD_END,8'hc0,2'bx0);
        step("Accept that word at the next definite handshake",1,1,1,1,GOOD_END,8'hc0,2'b10);
        step("Observe the verdict after the uncertain transfer",1,0,1,1,0,0,2'b11);
        step("Reset clears the ambiguous interval",0,0,0,1,0,0,2'b00);
        step("Accept early Idle after Start and one preamble octet",1,1,1,1,64'h07070707070755fb,8'hfd,2'b10);
        step("Deliver the paired preamble abort verdict",1,0,1,1,0,0,2'b11,2);
        step("Capture lane-four Start in the last partial frame",1,1,1,1,64'h555555fb07070707,8'h1f,2'b10);
        step("End observation before Terminate",1,0,1,1,0,0,2'b10);
        if (edges!=27 || verdicts!=6) $fatal(1,"Wrong monitor exercise counts edges=%0d verdicts=%0d",edges,verdicts);
        @(negedge clk);
        $display("XGMII_LEDGER_PASS edges=27 verdicts=6");
        $finish;
    end
endmodule
