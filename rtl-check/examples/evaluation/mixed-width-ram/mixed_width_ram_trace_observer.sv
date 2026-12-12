`ifdef __ICARUS__
`define MIXED_TRACE_TICK $simtime()
`else
`timescale 1fs/1fs
`define MIXED_TRACE_TICK $time
`endif
module mixed_width_ram_trace_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(mixed_width_ram_trace_tb.driven) begin
        drive_tick = `MIXED_TRACE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wr_en=%b,wr_addr=%b,wr_mask=%b,wr_data=%b,rd_en=%b,rd_addr=%b",
                 drive_tick, mixed_width_ram_trace_tb.rst_n, mixed_width_ram_trace_tb.wr_en, mixed_width_ram_trace_tb.wr_addr,
                 mixed_width_ram_trace_tb.wr_mask, mixed_width_ram_trace_tb.wr_data, mixed_width_ram_trace_tb.rd_en, mixed_width_ram_trace_tb.rd_addr);
    end
    always @(mixed_width_ram_trace_tb.checked) begin
        if (mixed_width_ram_trace_tb.expected_valid)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rd_valid=%b,rd_data=%b|rd_valid=%b,rd_data=%b",
                     drive_tick, `MIXED_TRACE_TICK, mixed_width_ram_trace_tb.scene, mixed_width_ram_trace_tb.expected_valid,
                     mixed_width_ram_trace_tb.expected_data, mixed_width_ram_trace_tb.rd_valid, mixed_width_ram_trace_tb.rd_data);
        else
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rd_valid=%b|rd_valid=%b,rd_data=%b",
                     drive_tick, `MIXED_TRACE_TICK, mixed_width_ram_trace_tb.scene, mixed_width_ram_trace_tb.expected_valid,
                     mixed_width_ram_trace_tb.rd_valid, mixed_width_ram_trace_tb.rd_data);
    end
endmodule
`undef MIXED_TRACE_TICK
