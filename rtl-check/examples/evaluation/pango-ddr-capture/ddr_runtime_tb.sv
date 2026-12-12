`timescale 1ns/1ps
module ddr_runtime_tb #(parameter integer SAMPLE_NS = 16, parameter integer RESET_DRIVE_PS = 63280);
    reg clk = 0, rst_n = 0, data_in = 0;
    reg [1:0] expected;
    wire [1:0] captured;
    ddr_capture dut (.*);
    always #20 clk = ~clk;
    initial begin
        #(RESET_DRIVE_PS * 1ps) data_in = 1;
        #11 data_in = 0;
    end

    task automatic exercise_pair(input [1:0] samples);
        @(negedge clk);
        #5 data_in = samples[0];
        @(posedge clk);
        #5 data_in = samples[1];
        @(negedge clk);
        @(posedge clk);
        @(posedge clk);
        expected = samples;
        #(SAMPLE_NS);
        if (captured !== expected)
            $fatal(1, "DDR input pair expected=%b actual=%b", expected, captured);
    endtask

    initial begin
        repeat (2) @(negedge clk);
        #5 rst_n = 1;
        exercise_pair(2'b01);
        exercise_pair(2'b10);
        exercise_pair(2'b00);
        exercise_pair(2'b11);
        exercise_pair(2'b10);
        exercise_pair(2'b01);
        $display("PANGO_IDDR_PAIRS 6");
        $finish;
    end
endmodule
