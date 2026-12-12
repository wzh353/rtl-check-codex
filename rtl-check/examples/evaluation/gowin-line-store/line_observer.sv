module line_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(line_tb.driven) if (line_tb.driven>0) begin
        drive_tick=$simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|wr_en=%b,word_addr=%b,wr_data=%b,pixel_en=%b,byte_addr=%b",
                drive_tick,line_tb.wr_en,line_tb.word_addr,line_tb.wr_data,line_tb.pixel_en,line_tb.byte_addr);
    end
    always @(line_tb.checked) if (line_tb.checked>0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|pixel=%b|pixel=%b",
                 drive_tick,$simtime(),line_tb.scene,line_tb.expected,line_tb.pixel);
endmodule
