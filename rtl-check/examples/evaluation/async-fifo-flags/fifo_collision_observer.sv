`timescale 1ns/1ps
module fifo_collision_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(fifo_collision_tb.request_driven) begin
        drive_tick = $simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wreq=%b,rreq=%b,wdata=%b",
            drive_tick, fifo_collision_tb.rst_n, fifo_collision_tb.wreq,
            fifo_collision_tb.rreq, fifo_collision_tb.wdata);
    end
    always @(fifo_collision_tb.word_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|word|rdata=%b|rdata=%b",
            drive_tick, $simtime(), fifo_collision_tb.scenario,
            fifo_collision_tb.expected_word, fifo_collision_tb.rdata);
endmodule
