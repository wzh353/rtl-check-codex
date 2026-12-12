`timescale 1ns/1ps

module output_counter_holdout;
    reg clk = 0;
    reg rst_n = 1;
    wire [2:0] led;
    integer index;

    output_counter dut (.clk(clk), .rst_n(rst_n), .led(led));
    always #7 clk = ~clk;

    task expect_after_edge(input [2:0] expected);
        @(posedge clk);
        #1;
        if (led !== expected)
            $fatal(1, "after edge expected %03b got %03b", expected, led);
    endtask

    initial begin
        #1 rst_n = 0;
        repeat (3) expect_after_edge(3'd0);
        @(negedge clk);
        #2 rst_n = 1;
        repeat (2) expect_after_edge(3'd0);
        for (index = 1; index <= 19; index = index + 1)
            expect_after_edge(index[2:0]);

        #2 rst_n = 0;
        #1;
        if (led !== 3'd3) $fatal(1, "count changed between rising edges");
        repeat (2) expect_after_edge(3'd0);
        #1 rst_n = 1;
        repeat (2) expect_after_edge(3'd0);
        expect_after_edge(3'd1);
        $display("PANGO_OUTPUT_HOLDOUT_PASS");
        $finish;
    end
endmodule
