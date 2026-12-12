module axi_burst_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    always @(axi_burst_tb.driven) if (axi_burst_tb.driven > 0) begin
        drive_tick = $simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|rst_n=%b,req_valid=%b,req_addr=%b,req_bytes=%b,arready=%b",
                drive_tick, axi_burst_tb.rst_n, axi_burst_tb.req_valid, axi_burst_tb.req_addr,
                axi_burst_tb.req_bytes, axi_burst_tb.arready);
    end

    always @(axi_burst_tb.checked_control) if (axi_burst_tb.checked_control > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|req_ready=%b,req_rejected=%b,arvalid=%b|req_ready=%b,req_rejected=%b,arvalid=%b",
                 drive_tick, $simtime(), axi_burst_tb.scene, axi_burst_tb.expected_control[2],
                 axi_burst_tb.expected_control[1], axi_burst_tb.expected_control[0],
                 axi_burst_tb.req_ready, axi_burst_tb.req_rejected, axi_burst_tb.arvalid);

    always @(axi_burst_tb.checked_ar) if (axi_burst_tb.checked_ar > 0)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|address|araddr=%b,arlen=%b,arsize=010,arburst=01,ar_payload_bytes=%b|araddr=%b,arlen=%b,arsize=%b,arburst=%b,ar_payload_bytes=%b",
                 drive_tick, $simtime(), axi_burst_tb.scene, axi_burst_tb.expected_addr,
                 axi_burst_tb.expected_len, axi_burst_tb.expected_payload,
                 axi_burst_tb.araddr, axi_burst_tb.arlen,
                 axi_burst_tb.arsize, axi_burst_tb.arburst, axi_burst_tb.ar_payload_bytes);
endmodule
