`timescale 1ns/1ps
module gpio_pad_smoke_tb;
    reg [7:0] output_enable,open_drain,tx,peer_enable,peer_data;
    tri [7:0] pad;
    wire [7:0] rx;
    gpio_pad_bank dut(.*);
    genvar i;
    generate for(i=0;i<8;i=i+1) assign pad[i]=peer_enable[i]?peer_data[i]:1'bz; endgenerate
    initial begin
        output_enable=8'hff;open_drain=0;tx=8'ha5;peer_enable=0;peer_data=0;#2;
        if({pad,rx}!==16'ha5a5) $fatal(1,"push-pull write");
        output_enable=0;peer_enable=8'hff;peer_data=8'h3c;#2;
        if({pad,rx}!==16'h3c3c) $fatal(1,"input read");
        $display("SMOKE_PASS"); $finish;
    end
endmodule
