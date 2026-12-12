`timescale 1ns/1ps
module silence_tb;
    reg bclk=0, rst_n=0, ws=1, sd=0;
    wire word_valid, sample_channel;
    wire [23:0] sample;
    i2s_rx dut(.*);
    always #5 bclk=~bclk;
    integer i, words=0;
    initial begin
        repeat (2) @(negedge bclk);
        rst_n=1;
        for (i=0; i<195; i=i+1) begin
            @(negedge bclk);
            if (i%32==0) ws=~ws;
            @(posedge bclk); #1;
            if (word_valid) begin
                if (sample !== 24'b0) $fatal(1,"Silent input produced %h",sample);
                words=words+1;
            end
        end
        if (words!=6) $fatal(1,"Silent slots expected=6 actual=%0d",words);
        $display("SILENCE_PASS"); $finish;
    end
endmodule
