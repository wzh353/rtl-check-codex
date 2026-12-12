`ifdef __ICARUS__
`define AXI_WRITE_TICK $simtime()
`else
`timescale 1fs/1fs
`define AXI_WRITE_TICK $time
`endif
module axi_write_dma_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(axi_write_dma_tb.driven) begin
        drove_at=`AXI_WRITE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,req_valid=%b,req_addr=%b,req_bytes=%b,s_valid=%b,s_data=%b,s_keep=%b,awready=%b,wready=%b,bvalid=%b,bresp=%b,status_ready=%b",
                 drove_at,axi_write_dma_tb.rst_n,axi_write_dma_tb.req_valid,axi_write_dma_tb.req_addr,
                 axi_write_dma_tb.req_bytes,axi_write_dma_tb.s_valid,axi_write_dma_tb.s_data,axi_write_dma_tb.s_keep,
                 axi_write_dma_tb.awready,axi_write_dma_tb.wready,axi_write_dma_tb.bvalid,axi_write_dma_tb.bresp,axi_write_dma_tb.status_ready);
    end
    always @(axi_write_dma_tb.checked_control)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|req_ready=%b,s_ready=%b,awvalid=%b,wvalid=%b,bready=%b,status_valid=%b|req_ready=%b,s_ready=%b,awvalid=%b,wvalid=%b,bready=%b,status_valid=%b",
                 drove_at,`AXI_WRITE_TICK,axi_write_dma_tb.scene,
                 axi_write_dma_tb.expected_control[5],axi_write_dma_tb.expected_control[4],axi_write_dma_tb.expected_control[3],
                 axi_write_dma_tb.expected_control[2],axi_write_dma_tb.expected_control[1],axi_write_dma_tb.expected_control[0],
                 axi_write_dma_tb.req_ready,axi_write_dma_tb.s_ready,axi_write_dma_tb.awvalid,
                 axi_write_dma_tb.wvalid,axi_write_dma_tb.bready,axi_write_dma_tb.status_valid);
    always @(axi_write_dma_tb.checked_aw)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|address|awaddr=%b,awlen=%b,awsize=%b,awburst=%b|awaddr=%b,awlen=%b,awsize=%b,awburst=%b",
                 drove_at,`AXI_WRITE_TICK,axi_write_dma_tb.scene,axi_write_dma_tb.expected_aw[39:8],
                 axi_write_dma_tb.expected_aw[7:0],3'd2,2'b01,
                 axi_write_dma_tb.awaddr,axi_write_dma_tb.awlen,axi_write_dma_tb.awsize,axi_write_dma_tb.awburst);
    always @(axi_write_dma_tb.checked_w)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|datum|wdata=%b,wstrb=%b,wlast=%b|wdata=%b,wstrb=%b,wlast=%b",
                 drove_at,`AXI_WRITE_TICK,axi_write_dma_tb.scene,axi_write_dma_tb.expected_w[36:5],
                 axi_write_dma_tb.expected_w[4:1],axi_write_dma_tb.expected_w[0],axi_write_dma_tb.wdata,axi_write_dma_tb.wstrb,axi_write_dma_tb.wlast);
    always @(axi_write_dma_tb.checked_status)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|completion|status_code=%b,status_resp=%b|status_code=%b,status_resp=%b",
                 drove_at,`AXI_WRITE_TICK,axi_write_dma_tb.scene,axi_write_dma_tb.expected_status[3:2],
                 axi_write_dma_tb.expected_status[1:0],axi_write_dma_tb.status_code,axi_write_dma_tb.status_resp);
endmodule
`undef AXI_WRITE_TICK
