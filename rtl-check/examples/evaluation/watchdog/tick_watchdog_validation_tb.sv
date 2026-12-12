`timescale 1ns/1ps
module tick_watchdog_validation_tb;
    reg clk = 0, rst_n, tick, kick;
    wire expired;
    wire [2:0] silence;
    integer cycles_since_service, trial, cycle;
    reg [11:0] history;

    tick_watchdog #(.LIMIT(3'd3)) dut (.*);

    task automatic check_edge(input [2:0] controls);
        reg expected_expired;
        reg [2:0] expected_silence;
        {rst_n, tick, kick} = controls;
        #1 clk = 1;
        if (rst_n && !kick)
            cycles_since_service = cycles_since_service + tick;
        else
            cycles_since_service = 0;
        expected_expired = cycles_since_service >= 3;
        expected_silence = expected_expired ? 3'd3 : cycles_since_service[2:0];
        #1;
        if ({expired, silence} !== {expected_expired, expected_silence})
            $fatal(1, "history %0d edge %0d expected expired=%b silence=%0d, got expired=%b silence=%0d",
                trial, cycle, expected_expired, expected_silence, expired, silence);
        clk = 0;
    endtask

    initial begin
        for (trial = 0; trial < 4096; trial = trial + 1) begin
            history = trial[11:0];
            cycle = -1;
            check_edge(3'b000);
            for (cycle = 0; cycle < 4; cycle = cycle + 1)
                check_edge(history[3*cycle +: 3]);
        end
        $display("CHECKED_HISTORIES %0d", trial);
        $display("WATCHDOG_VALIDATION_PASS");
        $finish;
    end
endmodule
