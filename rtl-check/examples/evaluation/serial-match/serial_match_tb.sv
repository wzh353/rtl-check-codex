`timescale 1ns/1ps
module serial_match_tb;
    reg clk = 0, rst_n, sample_en, serial_in;
    wire matched;
    serial_match dut (.*);

    task automatic cycle(input reset_n, enable, data_bit, expected);
        {rst_n, sample_en, serial_in} = {reset_n, enable, data_bit};
        #5 clk = 1;
        #1;
        if (matched !== expected)
            $fatal(1, "expected matched=%b, got %b", expected, matched);
        #4 clk = 0;
    endtask

    initial begin
        cycle(0, 0, 0, 0);
        cycle(1, 1, 1, 0);
        cycle(1, 0, 1, 0);
        cycle(1, 1, 0, 0);
        cycle(1, 1, 1, 0);
        cycle(1, 1, 1, 1);
        cycle(1, 1, 0, 0);
        cycle(1, 1, 1, 0);
        cycle(1, 1, 1, 1);
        cycle(0, 0, 1, 0);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
