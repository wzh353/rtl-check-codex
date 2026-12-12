`ifdef __ICARUS__
`define UART_WAVE_TICK $simtime()
`else
`timescale 1fs/1fs
`define UART_WAVE_TICK $time
`endif

module uart_frame_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(uart_frame_tb.driven) begin
        drove_at = `UART_WAVE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,serial_rx=%b",
            drove_at, uart_frame_tb.rst_n, uart_frame_tb.serial_rx);
    end
    always @(uart_frame_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|receiver|out_valid=%b,frame_error=%b,out_data=%b|out_valid=%b,frame_error=%b,out_data=%b",
            drove_at, `UART_WAVE_TICK, uart_frame_tb.scene,
            uart_frame_tb.expected_valid, uart_frame_tb.expected_error, uart_frame_tb.expected_data,
            uart_frame_tb.out_valid, uart_frame_tb.frame_error, uart_frame_tb.out_data);
    end
endmodule

`undef UART_WAVE_TICK
