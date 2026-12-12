`timescale 1ns/1ps

module output_counter_tb;
    reg clk = 0;
    reg rst_n = 0;
    wire [2:0] led;
    reg [2:0] expected;
    integer cycle;

    output_counter dut (.clk(clk), .rst_n(rst_n), .led(led));
    always #10 clk = ~clk;

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        for (cycle = 1; cycle <= 18; cycle = cycle + 1) begin
            @(posedge clk);
            expected = cycle > 2 ? (cycle - 2) % 8 : 0;
            #15;
            if (led !== expected)
                $fatal(1, "cycle %0d expected %03b got %03b", cycle, expected, led);
        end
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
