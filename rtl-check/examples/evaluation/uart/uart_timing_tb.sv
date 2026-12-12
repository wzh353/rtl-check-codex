`timescale 1ns/1ps

module uart_timing_tb;
    localparam integer START_CYCLES = 4;
    localparam integer BIT_CYCLES = 8;
    localparam integer RESULT_CYCLE = START_CYCLES + 9 * BIT_CYCLES;
    logic clk = 0, rst_n = 0, serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    task automatic frame(input logic [7:0] value, input logic stop_bit, input integer phase);
        @(negedge clk);
        #(phase);
        serial_rx = 0;
        fork
            begin
                #80;
                for (integer index = 0; index < 8; index++) begin
                    serial_rx = value[index];
                    #80;
                end
                serial_rx = stop_bit;
                #80;
                serial_rx = 1;
                #80;
            end
            begin
                @(posedge clk);
                for (integer elapsed = 0; elapsed <= RESULT_CYCLE + 1; elapsed++) begin
                    logic expected_valid, expected_error;
                    expected_valid = elapsed == RESULT_CYCLE && stop_bit;
                    expected_error = elapsed == RESULT_CYCLE && !stop_bit;
                    #1;
                    if ({out_valid, frame_error} !== {expected_valid, expected_error})
                        $fatal(1, "UART timing phase=%0d byte=%h cycle=%0d expected=%b/%b actual=%b/%b",
                            phase, value, elapsed, expected_valid, expected_error, out_valid, frame_error);
                    if (expected_valid && out_data !== value)
                        $fatal(1, "UART timing byte=%h actual=%h", value, out_data);
                    if (elapsed < RESULT_CYCLE + 1)
                        @(posedge clk);
                end
            end
        join
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        frame(8'h96, 1, 0);
        frame(8'h3d, 1, 2);
        frame(8'ha5, 1, 4);
        frame(8'h5a, 0, 2);
        $display("UART_TIMING_PASS frames=4 phases=3");
        $finish;
    end
endmodule
