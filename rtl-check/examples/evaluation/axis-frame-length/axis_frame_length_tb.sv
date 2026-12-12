`timescale 1ns/1ps
module axis_frame_length_tb;
    reg clk=0, rst_n=0;
    reg s_valid=0, s_last=0, m_ready=0;
    reg [3:0] s_keep=0;
    wire s_ready, m_valid, m_overflow;
    wire [3:0] m_length;
    axis_frame_length dut(.*);
    always #5 clk = !clk;

    string scene;
    reg expect_ready, expect_valid, expect_overflow;
    reg [3:0] expect_length;
    integer cycles=0, payload_checks=0;
    event driven, checked_control, checked_result;

    task automatic step(input string label, input bit reset_n, valid, last, take,
                        input [3:0] keep, input bit want_ready, want_valid,
                        input [3:0] want_length, input bit want_overflow);
        @(negedge clk);
        scene=label;
        {rst_n,s_valid,s_last,m_ready,s_keep}={reset_n,valid,last,take,keep};
        {expect_ready,expect_valid,expect_length,expect_overflow}={want_ready,want_valid,want_length,want_overflow};
        -> driven;
        @(posedge clk);
        -> checked_control;
        if ({s_ready,m_valid} !== {expect_ready,expect_valid})
            $fatal(1,"%s expected ready/valid=%b%b actual=%b%b",scene,expect_ready,expect_valid,s_ready,m_valid);
        if (expect_valid) begin
            -> checked_result;
            if ({m_length,m_overflow} !== {expect_length,expect_overflow})
                $fatal(1,"%s expected length=%0d overflow=%b actual length=%0d overflow=%b",
                       scene,expect_length,expect_overflow,m_length,m_overflow);
            payload_checks=payload_checks+1;
        end
        cycles=cycles+1;
    endtask

    initial begin
        step("Synchronous reset",                              0,0,0,0,4'h0, 0,0, 0,0);
        step("Accept an empty frame",                         1,1,1,0,4'h0, 1,0, 0,0);
        step("Hold result against a blocked head",            1,1,0,0,4'hb, 0,1, 0,0);
        step("Keep the same head blocked",                    1,1,0,0,4'hb, 0,1, 0,0);
        step("Consume empty result and accept gapped keep",   1,1,0,1,4'hb, 1,1, 0,0);
        step("Count the fourth through seventh bytes",        1,1,0,1,4'hf, 1,0, 0,0);
        step("Count the eighth through eleventh bytes",       1,1,0,1,4'hf, 1,0, 0,0);
        step("Accept the exactly full count tail",            1,1,1,1,4'hf, 1,0, 0,0);
        step("Exact limit is not overflow",                   1,1,0,0,4'hf, 0,1,15,0);
        step("Consume exact result and accept next frame",    1,1,0,1,4'hf, 1,1,15,0);
        step("Accumulate eight bytes",                        1,1,0,1,4'hf, 1,0, 0,0);
        step("Accumulate twelve bytes",                       1,1,0,1,4'hf, 1,0, 0,0);
        step("Accept a sixteenth byte in this frame",         1,1,1,1,4'hf, 1,0, 0,0);
        step("Consume overflow and replace with empty frame",1,1,1,1,4'h0, 1,1,15,1);
        step("Replacement result has no residual overflow", 1,0,0,0,4'h0, 0,1, 0,0);
        step("Reset flushes the pending result",              0,0,0,0,4'h0, 0,1, 0,0);
        step("No pending result after reset",                 1,0,0,1,4'h0, 1,0, 0,0);
        #1;
        $display("FRAME_LENGTH_PASS cycles=%0d results=%0d",cycles,payload_checks);
        $finish;
    end
endmodule
