`timescale 1ns/1ps
module ddr_pairs_tb;
    reg clk = 0;
    reg [3:0] pad, previous_fall;
    wire [3:0] rise_q, fall_q;
    integer rising, falling, pairs = 0;
    ddr_input dut (.*);

    initial begin
        // Let time-zero clock initialization complete while the input is still unknown.
        #1;
        for (rising = 0; rising < 16; rising = rising + 1) begin
            for (falling = 0; falling < 16; falling = falling + 1) begin
                pad = rising[3:0];
                #2 clk = 1;
                #1;
                if (rise_q !== rising[3:0] || fall_q !== previous_fall)
                    $fatal(1, "pair %0d rising expected=%b/%b actual=%b/%b", pairs, rising[3:0], previous_fall, rise_q, fall_q);
                pad = falling[3:0];
                #2 clk = 0;
                #1;
                if (fall_q !== falling[3:0] || rise_q !== rising[3:0])
                    $fatal(1, "pair %0d falling expected=%b/%b actual=%b/%b", pairs, rising[3:0], falling[3:0], rise_q, fall_q);
                previous_fall = falling[3:0];
                pairs = pairs + 1;
            end
        end
        $display("CHECKED_DDR_PAIRS %0d", pairs);
        $display("DDR_PAIRS_PASS");
        $finish;
    end
endmodule
