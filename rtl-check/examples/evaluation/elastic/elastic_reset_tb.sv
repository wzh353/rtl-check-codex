`timescale 1ns/1ps

module elastic_reset_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic in_valid = 0;
    logic [7:0] in_data = 8'h6d;
    logic in_last = 1;
    logic out_ready = 0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;

    elastic_stage dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        in_valid = 1;
        @(posedge clk);
        #1;
        if ({out_valid, out_last, out_data} !== {2'b11, 8'h6d})
            $fatal(1, "could not queue a word before reset");

        @(negedge clk);
        rst_n = 0;
        @(posedge clk);
        #1;
        if (out_valid !== 1'b0)
            $fatal(1, "reset must flush a stalled word even with in_valid high");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
