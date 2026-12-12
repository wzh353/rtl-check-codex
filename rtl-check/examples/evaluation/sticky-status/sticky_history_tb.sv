`timescale 1ns/1ps
module sticky_history_tb;
    reg clk = 0, rst_n = 0, request = 0, clear_pending = 0;
    wire [1:0] status;
    reg expected_pending;
    reg [11:0] sequence_bits;
    integer trial, index;
    sticky_status dut (.*);

    initial begin
        for (trial = 0; trial < 4096; trial = trial + 1) begin
            sequence_bits = trial[11:0];
            {rst_n, request, clear_pending} = 3'b000;
            #2 clk = 1;
            #1;
            expected_pending = 0;
            if (status !== 2'b00) $fatal(1, "reset trial=%0d actual=%b", trial, status);
            clk = 0;
            for (index = 0; index < 4; index = index + 1) begin
                #1 {rst_n, request, clear_pending} = sequence_bits[index*3 +: 3];
                #1;
                if (status !== {expected_pending, request}) $fatal(1, "before sampling trial=%0d step=%0d", trial, index);
                clk = 1;
                if (!rst_n) expected_pending = 0;
                else if (request) expected_pending = 1;
                else if (clear_pending) expected_pending = 0;
                #1;
                if (status !== {expected_pending, request}) $fatal(1, "after sampling trial=%0d step=%0d", trial, index);
                clk = 0;
            end
        end
        $display("CHECKED_STICKY_HISTORIES %0d", trial);
        $display("STICKY_HISTORY_PASS");
        $finish;
    end
endmodule
