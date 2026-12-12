`timescale 1ns/1ps
module tick_watchdog_tb;
    reg clk = 0, rst_n, tick, kick;
    wire expired;
    wire [2:0] silence;

    tick_watchdog #(.LIMIT(3)) dut (.*);
    always #5 clk = ~clk;

    task automatic step(input reset_n, tick_now, kick_now, input [2:0] expected);
        @(negedge clk);
        rst_n = reset_n;
        tick = tick_now;
        kick = kick_now;
        @(posedge clk);
        #1;
        if ({expired, silence} !== {1'b0, expected})
            $fatal(1, "expected expired=0 silence=%0d, got expired=%b silence=%0d", expected, expired, silence);
    endtask

    initial begin
        rst_n = 0;
        tick = 0;
        kick = 0;
        step(0, 0, 0, 0);
        step(1, 1, 0, 1);
        step(1, 0, 0, 1);
        step(1, 1, 0, 2);
        step(1, 1, 1, 0);
        step(1, 1, 0, 1);
        step(0, 0, 0, 0);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
