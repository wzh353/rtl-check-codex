`ifdef __ICARUS__
`timescale 1ns/1ps
`define WAIT_TICK $simtime()
`else
`timescale 1fs/1fs
`define WAIT_TICK $time
`endif
module wait_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(wait_wave_tb.drove) begin
        drive_tick=`WAIT_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst=%b,in_valid=%b,in_byte=%b,out_ready=%b",
                 drive_tick,wait_wave_tb.rst,wait_wave_tb.in_valid,wait_wave_tb.in_byte,wait_wave_tb.out_ready);
    end
    always @(wait_wave_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                 drive_tick,`WAIT_TICK,wait_wave_tb.scene,wait_wave_tb.expected_control[1],
                 wait_wave_tb.expected_control[0],wait_wave_tb.in_ready,wait_wave_tb.out_valid);
        if (wait_wave_tb.expected_control[0])
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|payload|out_byte=%b|out_byte=%b",
                     drive_tick,`WAIT_TICK,wait_wave_tb.scene,wait_wave_tb.expected_data,wait_wave_tb.out_byte);
    end
endmodule
`undef WAIT_TICK
