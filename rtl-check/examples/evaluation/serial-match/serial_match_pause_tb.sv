`timescale 1ns/1ps
module serial_match_pause_tb;
    reg clk = 0, rst_n, sample_en, serial_in;
    wire matched;
    integer frame = 0;
    serial_match dut (.*);

    task automatic drive_and_check(input [2:0] drive, input expected);
        {rst_n, sample_en, serial_in} = drive;
        frame = frame + 1;
        #1;
        if (matched !== expected)
            $fatal(1, "sample %0d expected matched=%b, got %b", frame, expected, matched);
        #4 clk = 1;
        #5 clk = 0;
    endtask

    initial begin
        drive_and_check(3'b000, 0);
        drive_and_check(3'b111, 0);
        drive_and_check(3'b110, 0);
        drive_and_check(3'b111, 0);
        drive_and_check(3'b111, 0);
        drive_and_check(3'b100, 1);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
