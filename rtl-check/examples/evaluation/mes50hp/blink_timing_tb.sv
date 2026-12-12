`timescale 1ns/1ps

module blink_timing_tb #(parameter integer SAMPLE_NS = 15);
    logic clk = 0;
    logic rst_n = 0;
    wire led;
    logic expected_led = 0;
    integer cycle = 0;
    integer count = 0;

    mes50hp_blink #(.COUNTER_BITS(3)) dut (clk, rst_n, led);
    always #10 clk = ~clk;

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        for (cycle = 1; cycle <= 18; cycle++) begin
            @(posedge clk);
            if (cycle > 2) count = (count + 1) % 8;
            expected_led = count >= 4;
            #(SAMPLE_NS);
            if (led !== expected_led)
                $fatal(1, "blink cycle=%0d sample=%0d ns expected=%b actual=%b",
                       cycle, SAMPLE_NS, expected_led, led);
        end
        $display("PANGO_SDF_PASS samples=18 offset=%0d ns", SAMPLE_NS);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
