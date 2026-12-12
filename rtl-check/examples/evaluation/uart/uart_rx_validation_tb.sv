`timescale 1ns/1ps

module uart_rx_validation_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;
    integer received = 0;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    task automatic transmit(input logic [7:0] data);
        logic [9:0] frame;
        frame = {1'b1, data, 1'b0};
        for (integer bit_index = 0; bit_index < 10; bit_index = bit_index + 1) begin
            serial_rx = frame[bit_index];
            repeat (8) @(negedge clk);
        end
    endtask

    always @(posedge clk) begin
        #1;
        if (frame_error) $fatal(1, "valid back-to-back frames must not signal an error");
        if (out_valid) begin
            if (received >= 2 || out_data !== (received == 0 ? 8'hc5 : 8'h2b))
                $fatal(1, "wrong word in independent back-to-back sequence at index %0d", received);
            received = received + 1;
        end
    end

    initial begin
        @(negedge clk);
        rst_n = 1;
        transmit(8'hc5);
        transmit(8'h2b);
        repeat (16) @(negedge clk);
        if (received != 2) $fatal(1, "independent back-to-back sequence received %0d bytes", received);
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
