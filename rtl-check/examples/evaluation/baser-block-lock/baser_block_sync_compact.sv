`timescale 1ns/1ps
module baser_block_sync_compact (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rx_valid,
    input  wire [1:0] rx_header,
    input  wire       slip_ready,
    output wire       slip_valid,
    output wire       block_lock,
    output wire       block_valid
);
    baser_block_sync #(.BLOCK_WINDOW(8),.INVALID_LIMIT(3),.SLIP_SETTLE(2)) impl(.*);
endmodule
