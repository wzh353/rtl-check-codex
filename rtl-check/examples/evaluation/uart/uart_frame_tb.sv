`timescale 1ns/1ps

module uart_frame_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic serial_rx = 1;
    wire [7:0] out_data;
    wire out_valid, frame_error;
    logic expected_valid, expected_error;
    logic [7:0] expected_data;
    bit awaiting_result = 0;
    integer driven = 0, checked = 0;
    string scene;

    uart_rx dut (.*);
    always #5 clk = ~clk;

    always @(posedge clk) begin
        #1;
        if (rst_n && {out_valid, frame_error} !== 2'b00) begin
            if (!awaiting_result)
                $fatal(1, "unexpected UART event: valid=%b frame_error=%b", out_valid, frame_error);
            if ({out_valid, frame_error, out_data} !== {expected_valid, expected_error, expected_data})
                $fatal(1, "UART result mismatch in %s actual=%b/%b/%b expected=%b/%b/%b",
                    scene, out_valid, frame_error, out_data, expected_valid, expected_error, expected_data);
            awaiting_result = 0;
            checked = checked + 1;
        end
    end

    task automatic send_bit(input logic value);
        serial_rx = value;
        #80;
    endtask

    task automatic send_frame(
        input logic [7:0] wire_data,
        input logic stop_bit,
        input logic [7:0] wanted_data,
        input string name
    );
        scene = name;
        expected_valid = stop_bit;
        expected_error = !stop_bit;
        expected_data = wanted_data;
        awaiting_result = 1;
        serial_rx = 0;
        driven = driven + 1;
        #80;
        for (integer index = 0; index < 8; index = index + 1)
            send_bit(wire_data[index]);
        send_bit(stop_bit);
        if (awaiting_result) $fatal(1, "no UART result in %s", scene);
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
        serial_rx = 0;
        #10 serial_rx = 1;
        #800;

        send_frame(8'h59, 0, 8'h00, "Low stop and extended low line");
        #880 serial_rx = 1;
        #80;
        send_frame(8'h96, 1, 8'h96, "First byte after idle");
        send_frame(8'h3d, 1, 8'h3d, "Adjacent byte");

        send_bit(0);
        send_bit(1);
        send_bit(0);
        rst_n = 0;
        serial_rx = 1;
        #40 rst_n = 1;
        #80;
        send_frame(8'b1x0z_0110, 1, 8'b1x0z_0110, "Four-state payload");

        send_bit(0);
        serial_rx = 1;
        #60;
        if (checked != 4) $fatal(1, "expected four checked UART results");
        $display("UART_FRAME_PASS events=%0d", checked);
        $finish;
    end
endmodule
