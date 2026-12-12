`timescale 1ns/1ps
module comma_align_tb;
    logic clk = 0;
    logic rst_n = 0, rx_valid = 0;
    logic [9:0] rx_raw = 0;
    wire locked, aligned_valid;
    wire [3:0] align_phase;
    wire [9:0] aligned_word;
    logic [15:0] expected;
    string scene;
    event drove, checked;
    integer checks = 0;

    comma_align dut (.*);
    always #5 clk = ~clk;

    task automatic step(input string label_text, input logic reset_n, input logic valid,
                        input logic [9:0] raw, input logic want_lock, input logic [3:0] want_phase,
                        input logic want_valid, input logic [9:0] want_word);
        @(negedge clk);
        rst_n = reset_n;
        rx_valid = valid;
        rx_raw = raw;
        -> drove;
        @(posedge clk);
        #1;
        expected = {want_lock, want_phase, want_valid, want_word};
        scene = label_text;
        -> checked;
        if ({locked, align_phase, aligned_valid, aligned_word} !== expected)
            $fatal(1, "%s expected lock=%b phase=%0d valid=%b word=%h actual lock=%b phase=%0d valid=%b word=%h",
                scene, want_lock, want_phase, want_valid, want_word, locked, align_phase, aligned_valid, aligned_word);
        checks++;
    endtask

    initial begin
        step("Reset with RX valid", 0, 1, 10'h3ff, 0, 0, 0, 0);
        step("Save first raw chunk", 1, 1, 10'h3e0, 0, 0, 0, 0);
        step("First cross-boundary comma", 1, 1, 10'h01a, 0, 0, 0, 0);
        step("Idle between training commas", 1, 0, 10'h3ff, 0, 0, 0, 0);
        step("Confirm with complementary comma", 1, 1, 10'h135, 1, 3, 1, 10'h283);
        step("Publish first aligned data word", 1, 1, 10'h155, 1, 3, 1, 10'h2a6);
        step("Idle holds the aligned word", 1, 0, 10'h000, 1, 3, 0, 10'h2a6);
        step("Publish next aligned data word", 1, 1, 10'h1ab, 1, 3, 1, 10'h1aa);
        step("Reset flushes lock with RX valid", 0, 1, 10'h0ae, 0, 0, 0, 0);
        step("Collect fresh history after reset", 1, 1, 10'h3e0, 0, 0, 0, 0);
        step("Require a new confirmation", 1, 1, 10'h01a, 0, 0, 0, 0);
        #1;
        $display("COMMA_PUBLIC_PASS checks=%0d", checks);
        $finish;
    end
endmodule
