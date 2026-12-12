module bank_observer;
    time drive_tick;
    integer bit_number;
    string wanted;
    initial $display("RTL_WAVE_SEED|none");
    always @(bank_tb.driven) if(bank_tb.driven>0) begin
        drive_tick=$simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|wr_addr=%b,wr_mask=%b,wr_data=%b,rd_en=%b,rd_addr=%b",
                drive_tick,bank_tb.wr_addr,bank_tb.wr_mask,bank_tb.wr_data,bank_tb.rd_en,bank_tb.rd_addr);
    end
    always @(bank_tb.checked) if(bank_tb.checked>0) begin
        wanted="";
        for(bit_number=15;bit_number>=0;bit_number=bit_number-1) begin
            if(bank_tb.defined_bits[bit_number])
                wanted={wanted,bank_tb.expected[bit_number] ? "1" : "0"};
            else wanted={wanted,"?"};
        end
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|rd_data=%s|rd_data=%b",
                 drive_tick,$simtime(),bank_tb.scene,wanted,bank_tb.rd_data);
    end
endmodule
