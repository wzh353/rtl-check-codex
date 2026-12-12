module mixed_width_ram_observer;
    time driven_at;
    initial $display("RTL_WAVE_SEED|none");

    always @(mixed_width_ram_tb.driven) if (mixed_width_ram_tb.driven > 0) begin
        driven_at = $simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|wr_en=%b,wr_byte=%b,wr_data=%b,rd_en=%b,rd_word=%b",
                driven_at, mixed_width_ram_tb.wr_en, mixed_width_ram_tb.wr_byte,
                mixed_width_ram_tb.wr_data, mixed_width_ram_tb.rd_en, mixed_width_ram_tb.rd_word);
    end

    always @(mixed_width_ram_tb.checked) if (mixed_width_ram_tb.checked > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|word|rd_data=%b|rd_data=%b",
                 driven_at, $simtime(), mixed_width_ram_tb.scene,
                 mixed_width_ram_tb.expected, mixed_width_ram_tb.rd_data);
endmodule
