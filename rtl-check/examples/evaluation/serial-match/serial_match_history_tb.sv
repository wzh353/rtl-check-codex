`timescale 1ns/1ps
module serial_match_history_tb;
    reg clk = 0, rst_n, sample_en, serial_in;
    wire matched;
    reg accepted [0:6];
    integer used = 0, trial, index;
    reg [13:0] controls;
    serial_match dut (.*);

    task automatic sample(input reset_n, input [1:0] inputs);
        reg expected;
        {rst_n, sample_en, serial_in} = {reset_n, inputs};
        #1;
        expected = 1'b0;
        if (rst_n && used >= 4)
            expected = {accepted[used-4], accepted[used-3], accepted[used-2], accepted[used-1]} == 4'b1011;
        if (matched !== expected)
            $fatal(1, "trial %0d frame %0d expected matched=%b, got %b", trial, index, expected, matched);
        #4 clk = 1;
        if (!rst_n)
            used = 0;
        else if (sample_en) begin
            accepted[used] = serial_in;
            used = used + 1;
        end
        #5 clk = 0;
    endtask

    initial begin
        for (trial = 0; trial < 16384; trial = trial + 1) begin
            controls = trial[13:0];
            sample(0, 2'b00);
            for (index = 0; index < 7; index = index + 1)
                sample(1, controls[2*index +: 2]);
            sample(1, 2'b00);
        end
        $display("CHECKED_HISTORIES %0d", trial);
        $display("SERIAL_HISTORY_PASS");
        $finish;
    end
endmodule
