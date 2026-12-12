`ifdef __ICARUS__
`define AXI_READ_TICK $simtime()
`else
`timescale 1fs/1fs
`define AXI_READ_TICK $time
`endif
module axi_read_ids_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(axi_read_ids_tb.driven) begin
        drove_at=`AXI_READ_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,arvalid=%b,arid=%b,araddr=%b,arlen=%b,arsize=%b,arburst=%b,rready=%b",
                 drove_at,axi_read_ids_tb.rst_n,axi_read_ids_tb.arvalid,axi_read_ids_tb.arid,axi_read_ids_tb.araddr,
                 axi_read_ids_tb.arlen,axi_read_ids_tb.arsize,axi_read_ids_tb.arburst,axi_read_ids_tb.rready);
    end
    always @(axi_read_ids_tb.checked_control)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|arready=%b,rvalid=%b|arready=%b,rvalid=%b",
                 drove_at,`AXI_READ_TICK,axi_read_ids_tb.scene,axi_read_ids_tb.expected_control[1],
                 axi_read_ids_tb.expected_control[0],axi_read_ids_tb.arready,axi_read_ids_tb.rvalid);
    always @(axi_read_ids_tb.checked_response)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|response|rid=%b,rdata=%b,rresp=%b,rlast=%b|rid=%b,rdata=%b,rresp=%b,rlast=%b",
                 drove_at,`AXI_READ_TICK,axi_read_ids_tb.scene,axi_read_ids_tb.expected_r[36:35],axi_read_ids_tb.expected_r[34:3],
                 axi_read_ids_tb.expected_r[2:1],axi_read_ids_tb.expected_r[0],
                 axi_read_ids_tb.rid,axi_read_ids_tb.rdata,axi_read_ids_tb.rresp,axi_read_ids_tb.rlast);
endmodule
`undef AXI_READ_TICK
