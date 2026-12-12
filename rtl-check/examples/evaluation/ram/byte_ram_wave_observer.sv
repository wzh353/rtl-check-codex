`ifdef __ICARUS__
`define BYTE_RAM_TICK $simtime()
`else
`timescale 1fs/1fs
`define BYTE_RAM_TICK $time
`endif
module byte_ram_wave_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(byte_ram_wave_tb.driven) begin
        drive_tick = `BYTE_RAM_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wr_en=%b,wr_addr=%b,wr_mask=%b,wr_data=%b,rd_en=%b,rd_addr=%b",
                 drive_tick, byte_ram_wave_tb.rst_n, byte_ram_wave_tb.wr_en, byte_ram_wave_tb.wr_addr,
                 byte_ram_wave_tb.wr_mask, byte_ram_wave_tb.wr_data, byte_ram_wave_tb.rd_en, byte_ram_wave_tb.rd_addr);
    end
    always @(byte_ram_wave_tb.checked) begin
        if (byte_ram_wave_tb.expected_valid)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rd_valid=%b,rd_data=%b|rd_valid=%b,rd_data=%b",
                     drive_tick, `BYTE_RAM_TICK, byte_ram_wave_tb.scene, byte_ram_wave_tb.expected_valid,
                     byte_ram_wave_tb.expected_data, byte_ram_wave_tb.rd_valid, byte_ram_wave_tb.rd_data);
        else
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rd_valid=%b|rd_valid=%b,rd_data=%b",
                     drive_tick, `BYTE_RAM_TICK, byte_ram_wave_tb.scene, byte_ram_wave_tb.expected_valid,
                     byte_ram_wave_tb.rd_valid, byte_ram_wave_tb.rd_data);
    end
endmodule
`undef BYTE_RAM_TICK
