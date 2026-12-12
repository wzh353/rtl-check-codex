`timescale 1ns/1ps
module axis_frame_cdc_tb;
    localparam [1:0] SOURCE = 2'b10, SINK = 2'b01, BOTH = 2'b11;
    reg s_clk=0, m_clk=0, s_rst_n=1, m_rst_n=1;
    reg s_valid=0, s_last=0, s_bad=0, m_ready=0;
    reg [7:0] s_data=0;
    wire s_ready, m_valid, m_last;
    wire [7:0] m_data;
    reg expect_ready, expect_valid, expect_last;
    reg [7:0] expect_data;
    string scene;
    integer source_checks=0, sink_checks=0, data_checks=0;
    event driven, source_checked, sink_checked, payload_checked;

    axis_frame_cdc dut(.*);

    always @(posedge s_clk) begin
        -> source_checked;
        if (s_ready !== expect_ready)
            $fatal(1, "%s expected input ready=%b actual=%b", scene, expect_ready, s_ready);
        source_checks = source_checks + 1;
    end

    always @(posedge m_clk) begin
        -> sink_checked;
        if (m_valid !== expect_valid)
            $fatal(1, "%s expected output valid=%b actual=%b", scene, expect_valid, m_valid);
        sink_checks = sink_checks + 1;
        if (expect_valid) begin
            -> payload_checked;
            if ({m_last,m_data} !== {expect_last,expect_data})
                $fatal(1, "%s expected last=%b data=%h actual last=%b data=%h",
                       scene, expect_last, expect_data, m_last, m_data);
            data_checks = data_checks + 1;
        end
    end

    task automatic tick(input [1:0] clocks, input string label,
                        input bit ready, valid, last, input [7:0] data);
        scene=label; expect_ready=ready; expect_valid=valid; expect_last=last; expect_data=data;
        -> driven;
        #5; {s_clk,m_clk}=clocks;
        #5; {s_clk,m_clk}=0;
    endtask

    task automatic drive(input bit valid, last, bad, input [7:0] data);
        {s_valid,s_last,s_bad,s_data}={valid,last,bad,data};
    endtask

    initial begin
        #1; s_rst_n=0; m_rst_n=0;
        tick(BOTH,"Common reset",0,0,0,0);
        s_rst_n=1;
        tick(BOTH,"Source leaves reset first",1,0,0,0);
        m_rst_n=1;
        drive(1,0,0,8'h31);
        tick(BOTH,"Write first speculative word",1,0,0,0);
        drive(0,0,0,0);
        repeat (5) tick(SINK,"Incomplete frame must stay hidden",0,0,0,0);

        drive(1,1,0,8'h32);
        tick(SOURCE,"Accept good tail",1,0,0,0);
        drive(0,0,0,0);
        tick(BOTH,"Commit notification first stage",0,0,0,0);
        tick(BOTH,"Commit notification second stage",0,0,0,0);
        tick(BOTH,"Destination captures held commit end",0,0,0,0);
        drive(1,0,0,8'h41);
        tick(BOTH,"First committed word held",0,1,0,8'h31);
        tick(BOTH,"First committed word still held",0,1,0,8'h31);
        m_ready=1;
        tick(BOTH,"Take first committed word and accept next frame head",1,1,0,8'h31);
        drive(0,0,0,0);
        tick(SINK,"Take committed tail",0,1,1,8'h32);
        tick(SINK,"No committed data remains",0,0,0,0);

        drive(1,1,1,8'h42);
        tick(BOTH,"Discard bad frame at its tail",1,0,0,0);
        drive(0,0,0,0);
        repeat (5) tick(SINK,"Discarded frame must stay hidden",0,0,0,0);

        drive(1,1,0,8'h54);
        tick(BOTH,"Reuse discarded slots for a good frame",1,0,0,0);
        drive(0,0,0,0);
        repeat (3) tick(SINK,"Publish replacement frame",0,0,0,0);
        tick(SINK,"Take the replacement frame",0,1,1,8'h54);

        m_ready=0;
        repeat (2) tick(SOURCE,"Return commit acknowledgement",0,0,0,0);
        tick(SOURCE,"Source sees the returned acknowledgement",1,0,0,0);
        drive(1,1,0,8'h60);
        tick(SOURCE,"Accept a frame before common reset",1,0,0,0);
        drive(0,0,0,0);
        repeat (3) tick(SINK,"Synchronize frame before reset",0,0,0,0);
        tick(SINK,"Stall a committed frame before reset",0,1,1,8'h60);
        s_rst_n=0; m_rst_n=0;
        tick(BOTH,"Reset aborts the held frame",0,0,0,0);
        m_rst_n=1;
        tick(BOTH,"Read domain leaves reset first",0,0,0,0);
        s_rst_n=1;
        tick(BOTH,"No stale frame after reset",1,0,0,0);
        tick(SINK,"Sink keeps checking with source clock stopped",0,0,0,0);

        $display("AXIS_FRAME_CDC_PASS source=%0d sink=%0d data=%0d",source_checks,sink_checks,data_checks);
        $finish;
    end
endmodule
