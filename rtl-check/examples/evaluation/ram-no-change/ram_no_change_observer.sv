`ifdef __ICARUS__
`define HOLD_TRACE_TICK $simtime()
`else
`timescale 1fs/1fs
`define HOLD_TRACE_TICK $time
`endif
module ram_no_change_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(ram_no_change_tb.driven) begin
        drive_tick = `HOLD_TRACE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wr_en=%b,wr_addr=%b,wr_mask=%b,wr_data=%b,rd_en=%b,rd_addr=%b",
                 drive_tick, ram_no_change_tb.rst_n, ram_no_change_tb.wr_en, ram_no_change_tb.wr_addr,
                 ram_no_change_tb.wr_mask, ram_no_change_tb.wr_data, ram_no_change_tb.rd_en, ram_no_change_tb.rd_addr);
    end
    always @(ram_no_change_tb.checked) begin
        if (ram_no_change_tb.expected_queue[2])
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rsp_valid=%b,rsp_data=%b|rsp_valid=%b,rsp_data=%b",
                     drive_tick, `HOLD_TRACE_TICK, ram_no_change_tb.scene, ram_no_change_tb.expected_queue[2],
                     ram_no_change_tb.expected_words[2], ram_no_change_tb.rsp_valid, ram_no_change_tb.rsp_data);
        else
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rsp_valid=%b|rsp_valid=%b,rsp_data=%b",
                     drive_tick, `HOLD_TRACE_TICK, ram_no_change_tb.scene, ram_no_change_tb.expected_queue[2],
                     ram_no_change_tb.rsp_valid, ram_no_change_tb.rsp_data);
    end
endmodule
`undef HOLD_TRACE_TICK
