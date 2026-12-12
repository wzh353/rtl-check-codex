`timescale 1ns/1ps
module ddr_input_holdout;
    reg clk = 0, rst_n = 0, data_in = 1;
    wire [1:0] captured;
    ddr_capture dut (.*);
    always #20 clk = ~clk;

    initial begin
        repeat (2) @(negedge clk);
        #3 rst_n = 1;
        repeat (3) @(posedge clk);
        #2;
        if (captured !== 2'b11) $fatal(1, "DDR receiver did not capture both high samples");

        @(negedge clk);
        #3 rst_n = 0;
        data_in = 0;
        #1;
        if (captured !== 2'b00) $fatal(1, "DDR receiver did not clear on reset");
        @(negedge clk);
        #7 rst_n = 1;
        repeat (3) @(posedge clk);
        #2;
        if (captured !== 2'b00) $fatal(1, "DDR receiver leaked a sample across reset");

        @(posedge clk);
        #7 data_in = 1;
        repeat (2) @(posedge clk);
        #2;
        if (captured !== 2'b10) $fatal(1, "DDR receiver lost the first asymmetric pair after reset");
        $display("PANGO_IDDR_HOLDOUT_PASS");
        $finish;
    end
endmodule
