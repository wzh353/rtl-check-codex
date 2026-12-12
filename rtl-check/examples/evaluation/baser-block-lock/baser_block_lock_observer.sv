`ifdef __ICARUS__
`define BASER_TICK $simtime()
`else
`timescale 1fs/1fs
`define BASER_TICK $time
`endif
module baser_block_lock_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(baser_block_lock_tb.driven) begin
        drove_at=`BASER_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,rx_valid=%b,rx_header=%b,slip_ready=%b",
                 drove_at,baser_block_lock_tb.rst_n,baser_block_lock_tb.rx_valid,
                 baser_block_lock_tb.rx_header,baser_block_lock_tb.slip_ready);
    end
    always @(baser_block_lock_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|block_lock=%b,slip_valid=%b,block_valid=%b|block_lock=%b,slip_valid=%b,block_valid=%b",
                 drove_at,`BASER_TICK,baser_block_lock_tb.scene,
                 baser_block_lock_tb.expected[2],baser_block_lock_tb.expected[1],baser_block_lock_tb.expected[0],
                 baser_block_lock_tb.block_lock,baser_block_lock_tb.slip_valid,baser_block_lock_tb.block_valid);
endmodule
`undef BASER_TICK
