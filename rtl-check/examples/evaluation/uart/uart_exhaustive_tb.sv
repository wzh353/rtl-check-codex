`timescale 1ns/1ps

module uart_exhaustive_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;
    integer received = 0;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    task automatic transmit(input logic [7:0] value);
        logic [9:0] frame;
        frame = {1'b1, value, 1'b0};
        for (integer index = 0; index < 10; index = index + 1) begin
            serial_rx = frame[index];
            #80;
        end
    endtask

    always @(posedge clk) begin
        #1;
        if (rst_n) begin
            if (frame_error !== 1'b0)
                $fatal(1, "valid UART input signaled a framing error at byte %0d", received);
            if (out_valid) begin
                if (received >= 768 || out_data !== received[7:0])
                    $fatal(1, "UART receive sequence mismatch at byte %0d actual=%02h", received, out_data);
                received = received + 1;
            end
        end
    end

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        for (integer phase = 0; phase < 3; phase = phase + 1) begin
            @(negedge clk);
            #(1 + 3 * phase);
            for (integer value = 0; value < 256; value = value + 1)
                transmit(value[7:0]);
            if (received != (phase + 1) * 256)
                $fatal(1, "UART receive count mismatch for phase %0d", phase);
        end
        #100;
        $display("UART_VALIDATED frames=%0d phases=3", received);
        $finish;
    end
endmodule
