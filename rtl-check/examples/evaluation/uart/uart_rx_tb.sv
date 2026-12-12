`timescale 1ns/1ps

module uart_rx_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;
    integer received = 0, errors = 0;
    logic [7:0] last_byte;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    always @(posedge clk) begin
        #1;
        if (out_valid === 1'b1) begin
            last_byte = out_data;
            received = received + 1;
        end
        if (frame_error === 1'b1) errors = errors + 1;
    end

    task automatic send_bit(input logic bit_value);
        serial_rx = bit_value;
        repeat (8) @(negedge clk);
    endtask

    task automatic send_frame(input logic [7:0] data, input logic stop_bit);
        send_bit(0);
        for (integer bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
            send_bit(data[bit_index]);
        send_bit(stop_bit);
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        if ($test$plusargs("NOISY_LINE")) begin
            @(negedge clk);
            serial_rx = 0;
            @(negedge clk);
            serial_rx = 1;
            repeat (80) @(negedge clk);
            if (received != 0 || errors != 0)
                $fatal(1, "short start pulse expected 0 bytes and 0 errors, got bytes=%0d errors=%0d", received, errors);

            send_frame(8'h59, 0);
            send_bit(1);
            if (received != 0 || errors != 1)
                $fatal(1, "bad stop expected 0 bytes and 1 error, got bytes=%0d errors=%0d", received, errors);
        end

        send_frame(8'h96, 1);
        if (received != 1 || last_byte !== 8'h96)
            $fatal(1, "byte mismatch expected=96 actual=%02h count=%0d", last_byte, received);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
