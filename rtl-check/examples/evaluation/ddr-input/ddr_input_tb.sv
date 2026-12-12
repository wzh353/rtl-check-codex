`timescale 1ns/1ps
module ddr_input_tb;
    reg clk = 0;
    reg [3:0] pad, expected_rise, expected_fall;
    wire [3:0] rise_q, fall_q;
    event drove, check_rise, check_fall, check_updated;
    ddr_input dut (.*);

    // Each driven word differs from the preceding sample on that edge.
    task automatic capture(input bit level, input logic [3:0] word);
        #2 pad = word;
        -> drove;
        #3 clk = level;
        if (level) begin
            -> check_rise;
            if ({rise_q, fall_q} !== {expected_rise, expected_fall})
                $fatal(1, "before rising edge expected=%b/%b actual=%b/%b", expected_rise, expected_fall, rise_q, fall_q);
            @(rise_q);
            expected_rise = word;
        end else begin
            -> check_fall;
            if ({fall_q, rise_q} !== {expected_fall, expected_rise})
                $fatal(1, "before falling edge expected=%b/%b actual=%b/%b", expected_rise, expected_fall, rise_q, fall_q);
            @(fall_q);
            expected_fall = word;
        end
        -> check_updated;
        if (rise_q !== expected_rise || fall_q !== expected_fall)
            $fatal(1, "after capture level=%b expected=%b/%b actual=%b/%b", level, expected_rise, expected_fall, rise_q, fall_q);
        #1;
    endtask

    initial begin
        capture(1, 4'ha);
        capture(0, 4'h3);
        capture(1, 4'bxz01);
        capture(0, 4'b01zx);
        capture(1, 4'h5);
        capture(0, 4'hc);
        $display("RTL_CHECK_PASS");
        $finish;
    end
    initial #45 $fatal(1, "register did not change on its sampling edge");
endmodule
