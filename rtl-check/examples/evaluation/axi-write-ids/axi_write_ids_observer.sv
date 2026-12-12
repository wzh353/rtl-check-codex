`ifdef __ICARUS__
`define AXI_IDS_TICK $simtime()
`else
`timescale 1fs/1fs
`define AXI_IDS_TICK $time
`endif
module axi_write_ids_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(axi_write_ids_tb.driven) begin
        drove_at=`AXI_IDS_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,awvalid=%b,awid=%b,awaddr=%b,awlen=%b,awsize=%b,awburst=%b,wvalid=%b,wdata=%b,wstrb=%b,wlast=%b,bready=%b",
                 drove_at,axi_write_ids_tb.rst_n,axi_write_ids_tb.awvalid,axi_write_ids_tb.awid,axi_write_ids_tb.awaddr,
                 axi_write_ids_tb.awlen,axi_write_ids_tb.awsize,axi_write_ids_tb.awburst,axi_write_ids_tb.wvalid,
                 axi_write_ids_tb.wdata,axi_write_ids_tb.wstrb,axi_write_ids_tb.wlast,axi_write_ids_tb.bready);
    end
    always @(axi_write_ids_tb.checked_control)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|awready=%b,wready=%b,bvalid=%b|awready=%b,wready=%b,bvalid=%b",
                 drove_at,`AXI_IDS_TICK,axi_write_ids_tb.scene,axi_write_ids_tb.expected_control[2],
                 axi_write_ids_tb.expected_control[1],axi_write_ids_tb.expected_control[0],axi_write_ids_tb.awready,
                 axi_write_ids_tb.wready,axi_write_ids_tb.bvalid);
    always @(axi_write_ids_tb.checked_response)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|response|bid=%b,bresp=%b|bid=%b,bresp=%b",
                 drove_at,`AXI_IDS_TICK,axi_write_ids_tb.scene,axi_write_ids_tb.expected_response[3:2],
                 axi_write_ids_tb.expected_response[1:0],axi_write_ids_tb.bid,axi_write_ids_tb.bresp);
endmodule
`undef AXI_IDS_TICK
