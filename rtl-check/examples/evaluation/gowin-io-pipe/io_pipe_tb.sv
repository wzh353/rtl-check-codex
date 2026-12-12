`timescale 1ns/1ps
module io_pipe_tb;
    reg clk = 0, rst_n = 0;
    reg [3:0] d = 0;
    wire [3:0] tx;
    reg [3:0] expected_tx;
    int samples = 0;
    port_pipe dut(.*);
    always #10 clk = ~clk;

    task automatic compare(input bit enabled, input [3:0] value);
        @(negedge clk);
        #2;
        rst_n = enabled;
        d = value;
        @(posedge clk);
        #13;
        expected_tx = enabled ? value * 4'd3 : 4'd0;
        if (tx !== expected_tx)
            $fatal(1, "sample=%0d input=%h expected=%h actual=%h", samples, value, expected_tx, tx);
        samples = samples + 1;
    endtask

    initial begin
        compare(0, 4'd15);
        compare(1, 4'd1);
        compare(1, 4'd11);
        compare(1, 4'd5);
        compare(1, 4'd8);
        compare(0, 4'd7);
        compare(1, 4'd15);
        compare(1, 4'd0);
        if (samples != 8) $fatal(1, "Incomplete public sweep");
        $display("IO_PIPE_PASS samples=%0d", samples);
        $finish;
    end
endmodule
