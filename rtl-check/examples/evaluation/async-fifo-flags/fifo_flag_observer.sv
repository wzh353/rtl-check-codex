`timescale 1ns/1ps
module fifo_flag_observer;
    time drive_tick;

    initial $display("RTL_WAVE_SEED|none");
    always @(fifo_flag_wave_tb.driving) begin
        drive_tick=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wreq=%b,rreq=%b,wdata=%b",
            drive_tick,fifo_flag_wave_tb.rst_n,fifo_flag_wave_tb.wreq,fifo_flag_wave_tb.rreq,fifo_flag_wave_tb.wdata);
    end

    always @(fifo_flag_wave_tb.checking_empty)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Read clock edge %0d after writes|empty|rempty=%b|rempty=%b",
            drive_tick,$simtime(),fifo_flag_wave_tb.edge_number,fifo_flag_wave_tb.expected_flag,fifo_flag_wave_tb.rempty);

    always @(fifo_flag_wave_tb.checking_full)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Write clock edge %0d after read|full|wfull=%b|wfull=%b",
            drive_tick,$simtime(),fifo_flag_wave_tb.edge_number,fifo_flag_wave_tb.expected_flag,fifo_flag_wave_tb.wfull);
endmodule
