`timescale 1ns/1ps
module xgmii_fcs_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end

    logic rst_n=0,s_valid=0,m_ready=0;
    logic [63:0] s_rxd=0;
    logic [7:0] s_rxc=0;
    wire s_ready,m_valid,m_good,m_terminated;
    wire [2:0] m_error,m_start_lane,m_end_lane;
    wire [15:0] m_length;
    wire [31:0] m_seen_fcs,m_computed_fcs;
    xgmii_frame_check64 dut(.*);

    `include "xgmii_wire_vectors.svh"

    localparam [90:0] VERDICT_A={1'b1,1'b1,3'd0,16'd66,3'd4,3'd2,32'h7a84cac9,32'h7a84cac9};
    localparam [90:0] VERDICT_B={1'b0,1'b1,3'd5,16'd63,3'd0,3'd3,32'h6885ad6e,32'h42ad950c};
    localparam [90:0] VERDICT_C={1'b0,1'b1,3'd3,16'd60,3'd0,3'd1,32'hbc719f1f,32'hbc719f1f};
    event driven, checked_flow, checked_verdict;
    reg [8*90-1:0] scene;
    logic [1:0] expected_flow;
    logic [90:0] expected_verdict;
    integer steps=0, inputs=0, deliveries=0, verdicts=0;

    task automatic step(input [8*90-1:0] label,
                        input logic reset_n, source_valid, sink_ready,
                        input logic [63:0] data,
                        input logic [7:0] ctrl,
                        input logic [1:0] flow,
                        input logic [90:0] verdict=0);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        s_valid=source_valid;
        m_ready=sink_ready;
        s_rxd=data;
        s_rxc=ctrl;
        expected_flow=flow;
        expected_verdict=verdict;
        ->driven;
        @(posedge clk);
        steps++;
        if ({s_ready,m_valid} !== expected_flow)
            $fatal(1,"%0s expected flow=%b actual=%b",scene,expected_flow,{s_ready,m_valid});
        ->checked_flow;
        if (s_valid && s_ready) inputs++;
        if (m_valid && m_ready) deliveries++;
        if (!flow[0] && m_good !== 1'b0)
            $fatal(1,"%0s expected no valid verdict, got good=%b",scene,m_good);
        if (flow[0]) begin
            verdicts++;
            if ({m_good,m_terminated,m_error,m_length,m_start_lane,m_end_lane,m_seen_fcs,m_computed_fcs} !== expected_verdict)
                $fatal(1,"%0s expected good=%b term=%b error=%0d length=%0d start=%0d end=%0d seen=%h calc=%h actual good=%b term=%b error=%0d length=%0d start=%0d end=%0d seen=%h calc=%h",
                       scene,verdict[90],verdict[89],verdict[88:86],verdict[85:70],verdict[69:67],verdict[66:64],
                       verdict[63:32],verdict[31:0],m_good,m_terminated,m_error,m_length,m_start_lane,m_end_lane,m_seen_fcs,m_computed_fcs);
            ->checked_verdict;
        end
    endtask

    initial begin
        step("Reset frame checker",0,0,0,0,0,2'b00);
        frame_words(4,66,8'h31,32'h7a84cac9);
        for (integer i=0; i<word_count; i++) begin
            if (i==10)
                step("Input bubble between the two halves of the FCS",1,0,0,0,8'hff,2'b10);
            if (i==9)
                step("Frame A first two FCS bytes in lanes six and seven",1,1,0,wire_words[i],wire_controls[i],2'b10);
            else if (i==10)
                step("Frame A last two FCS bytes and Terminate",1,1,0,wire_words[i],wire_controls[i],2'b10);
            else
                step("Accept lane-four frame A word",1,1,0,wire_words[i],wire_controls[i],2'b10);
        end

        frame_words(0,63,8'h42,32'h6885ad6e,19);
        step("Good split FCS held while frame B is offered",1,1,0,wire_words[0],wire_controls[0],2'b01,VERDICT_A);
        step("Hold frame A verdict across second stalled edge",1,1,0,wire_words[0],wire_controls[0],2'b01,VERDICT_A);
        step("Deliver good A and accept Start of frame B",1,1,1,wire_words[0],wire_controls[0],2'b11,VERDICT_A);
        for (integer i=1; i<word_count; i++)
            step("Accept frame B word with one changed payload bit",1,1,1,wire_words[i],wire_controls[i],2'b10);

        frame_words(0,60,8'h53,32'hbc719f1f,-1,17);
        step("Deliver FCS mismatch verdict and accept Start of C",1,1,1,wire_words[0],wire_controls[0],2'b11,VERDICT_B);
        for (integer i=1; i<word_count; i++)
            step("Accept frame C word with a controlled Error symbol",1,1,1,wire_words[i],wire_controls[i],2'b10);
        step("Matching FCS cannot make a controlled Error symbol good",1,0,1,0,8'hff,2'b11,VERDICT_C);
        step("All three verdicts retired",1,0,1,0,8'hff,2'b10);
        if (steps!=37 || inputs!=31 || deliveries!=3 || verdicts!=5)
            $fatal(1,"Wrong frame campaign counts steps=%0d inputs=%0d outputs=%0d observations=%0d",steps,inputs,deliveries,verdicts);
        @(negedge clk);
        $display("XGMII_FCS_PASS steps=37 inputs=31 outputs=3 observations=5");
        $finish;
    end
endmodule
