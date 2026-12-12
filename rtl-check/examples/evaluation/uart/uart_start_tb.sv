`timescale 1ns/1ps

module uart_start_tb;
    localparam integer BIT_NS = 80;
    logic clk = 0, rst_n = 0, serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;
    integer received = 0;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    always @(posedge clk) begin
        #1;
        if (rst_n) begin
            if (frame_error !== 1'b0)
                $fatal(1, "Unexpected framing error in UART start qualification");
            if (out_valid) begin
                if (out_data !== 8'hff)
                    $fatal(1, "UART start qualification expected ff, got %h", out_data);
                received = received + 1;
            end
        end
    end

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
        serial_rx = 0;
        #25 serial_rx = 1;
        #(10 * BIT_NS);
        if (received != 0)
            $fatal(1, "UART accepted a pulse that ended before start confirmation");

        @(negedge clk);
        serial_rx = 0;
        #50 serial_rx = 1;
        #(10 * BIT_NS);
        if (received != 1)
            $fatal(1, "UART lost the pulse held through four-clock start confirmation");

        $display("UART_START_PASS events=%0d", received);
        $finish;
    end
endmodule
