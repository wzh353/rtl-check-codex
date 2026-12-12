`timescale 1ns/1ps

module queue_reset_tb;
    logic clk = 0, rst_n = 0;
    logic in_valid = 0, in_last = 0, out_ready = 1;
    logic [7:0] in_data = '0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;

    stream_queue #(.DEPTH(3), .DATA_WIDTH(8)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        in_valid = 1;
        in_data = 8'h69;
        in_last = 1;
        out_ready = 0;
        @(negedge clk);
        in_valid = 0;
        if (out_valid !== 1'b1 || {out_last, out_data} !== 9'h169)
            $fatal(1, "the original stalled head is missing");
        rst_n = 0;
        #1;
        if (out_valid !== 1'b1 || {out_last, out_data} !== 9'h169)
            $fatal(1, "the FIFO changed before the synchronous reset edge");
        @(posedge clk);
        #1;
        if (out_valid !== 1'b0 || in_ready !== 1'b1)
            $fatal(1, "reset did not discard a stalled head");
        @(negedge clk);
        rst_n = 1;
        in_valid = 1;
        in_data = 8'h35;
        in_last = 0;
        @(posedge clk);
        #1;
        if (out_valid !== 1'b1 || {out_last, out_data} !== 9'h035)
            $fatal(1, "a new word after reset must precede any old data");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
