module axi_read_dma_observer;
    time drive_tick;
    string expected_word;
    integer lane;
    initial $display("RTL_WAVE_SEED|none");

    always @(axi_read_dma_tb.driven) if (axi_read_dma_tb.driven > 0) begin
        drive_tick = $simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|rst_n=%b,req_valid=%b,req_addr=%b,req_bytes=%b,arready=%b,rvalid=%b,rdata=%b,rresp=%b,rlast=%b,m_ready=%b,status_ready=%b",
                drive_tick, axi_read_dma_tb.rst_n, axi_read_dma_tb.req_valid,
                axi_read_dma_tb.req_addr, axi_read_dma_tb.req_bytes, axi_read_dma_tb.arready,
                axi_read_dma_tb.rvalid, axi_read_dma_tb.rdata, axi_read_dma_tb.rresp,
                axi_read_dma_tb.rlast, axi_read_dma_tb.m_ready, axi_read_dma_tb.status_ready);
    end

    always @(axi_read_dma_tb.checked_control) if (axi_read_dma_tb.checked_control > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|req_ready=%b,arvalid=%b,rready=%b,m_valid=%b,status_valid=%b|req_ready=%b,arvalid=%b,rready=%b,m_valid=%b,status_valid=%b",
                 drive_tick, $simtime(), axi_read_dma_tb.scene, axi_read_dma_tb.expected_controls[4],
                 axi_read_dma_tb.expected_controls[3], axi_read_dma_tb.expected_controls[2],
                 axi_read_dma_tb.expected_controls[1], axi_read_dma_tb.expected_controls[0],
                 axi_read_dma_tb.req_ready, axi_read_dma_tb.arvalid, axi_read_dma_tb.rready,
                 axi_read_dma_tb.m_valid, axi_read_dma_tb.status_valid);

    always @(axi_read_dma_tb.checked_ar) if (axi_read_dma_tb.checked_ar > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|address|araddr=%b,arlen=%b,arsize=010,arburst=01|araddr=%b,arlen=%b,arsize=%b,arburst=%b",
                 drive_tick, $simtime(), axi_read_dma_tb.scene, axi_read_dma_tb.expected_araddr,
                 axi_read_dma_tb.expected_arlen, axi_read_dma_tb.araddr, axi_read_dma_tb.arlen,
                 axi_read_dma_tb.arsize, axi_read_dma_tb.arburst);

    always @(axi_read_dma_tb.checked_stream) if (axi_read_dma_tb.checked_stream > 0) begin
        expected_word = "";
        for (lane = 3; lane >= 0; lane = lane - 1) begin
            if (axi_read_dma_tb.expected_keep[lane])
                expected_word = {expected_word, $sformatf("%b", axi_read_dma_tb.expected_data[8*lane +:8])};
            else
                expected_word = {expected_word, "????????"};
        end
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|stream|m_data=%s,m_keep=%b,m_last=%b|m_data=%b,m_keep=%b,m_last=%b",
                 drive_tick, $simtime(), axi_read_dma_tb.scene, expected_word,
                 axi_read_dma_tb.expected_keep, axi_read_dma_tb.expected_last,
                 axi_read_dma_tb.m_data, axi_read_dma_tb.m_keep, axi_read_dma_tb.m_last);
    end

    always @(axi_read_dma_tb.checked_status) if (axi_read_dma_tb.checked_status > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|completion|status_code=%b,status_resp=%b|status_code=%b,status_resp=%b",
                 drive_tick, $simtime(), axi_read_dma_tb.scene, axi_read_dma_tb.expected_status_code,
                 axi_read_dma_tb.expected_status_resp, axi_read_dma_tb.status_code, axi_read_dma_tb.status_resp);
endmodule
