`timescale 1ns/1ps
module tick_watchdog_expiry_tb;
    reg clk = 0, rst_n, tick, kick;
    wire expired;
    wire [2:0] silence;
    reg [14:0] drives;
    integer step, expected_count;

    tick_watchdog #(.LIMIT(3'd3)) dut (.*);

    initial begin
        if (!$value$plusargs("DRIVES=%b", drives))
            drives = {3'b000, 3'b110, 3'b110, 3'b110, 3'b100};
        if (drives[14] !== 1'b0 || (^drives === 1'bx))
            $fatal(1, "DRIVES must begin with active reset and contain binary inputs");
        for (step = 1; step <= 5; step = step + 1) begin
            {rst_n, tick, kick} = drives[17 - 3*step -: 3];
            #1;
            $display("WATCHDOG_REPLAY step=%0d rst_n=%b tick=%b kick=%b expired=%b silence=%b",
                step, rst_n, tick, kick, expired, silence);
            if (step > 1 && {expired, silence} !== {(expected_count == 3), expected_count[2:0]})
                $fatal(1, "watchdog step %0d expected expired=%b silence=%0d, got expired=%b silence=%0d",
                    step, (expected_count == 3), expected_count, expired, silence);
            #4 clk = 1;
            if (!rst_n || kick)
                expected_count = 0;
            else if (tick && expected_count < 3)
                expected_count = expected_count + 1;
            #5 clk = 0;
        end
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
