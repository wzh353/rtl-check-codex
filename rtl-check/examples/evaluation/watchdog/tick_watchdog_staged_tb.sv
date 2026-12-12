`timescale 1ns/1ps

module tick_watchdog_staged_tb;
    localparam logic [2:0] LIMIT = 3'd3;
    logic clk = 0;
    logic rst_n = 0;
    logic tick = 0;
    logic kick = 0;
    wire expired;
    wire [2:0] silence;

    tick_watchdog #(.LIMIT(LIMIT)) dut (.*);
    always #5 clk = ~clk;

    logic [2:0] expected_silence = 0;

    task automatic step(input bit release_reset, input bit tick_now, input bit kick_now);
        logic [3:0] expected_before, expected_after;

        expected_before = {expected_silence == LIMIT, expected_silence};
        if (!release_reset || kick_now)
            expected_silence = 0;
        else if (tick_now && expected_silence < LIMIT)
            expected_silence = expected_silence + 1'b1;
        expected_after = {expected_silence == LIMIT, expected_silence};

        @(negedge clk);
        rst_n = release_reset;
        tick = tick_now;
        kick = kick_now;
        #1;
        if ({expired, silence} !== expected_before) begin
            $fatal(1, "Before edge expected expired=%b silence=%0d, actual expired=%b silence=%0d",
                   expected_before[3], expected_before[2:0], expired, silence);
        end
        @(posedge clk);
        #1;
        if ({expired, silence} !== expected_after)
            $fatal(1, "After edge expected expired=%b silence=%0d, actual expired=%b silence=%0d",
                   expected_after[3], expected_after[2:0], expired, silence);
    endtask

    initial begin
        step(0, 0, 0);
        step(1, 1, 0);
        step(1, 1, 0);
        step(1, 1, 0);
        step(1, 0, 0);
        step(1, 1, 0);
        step(1, 1, 1);
        step(1, 1, 0);
        step(0, 1, 1);
        step(1, 0, 0);
        $display("WATCHDOG_STAGED_PASS");
        $finish;
    end
endmodule
