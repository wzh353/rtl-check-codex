`ifdef __ICARUS__
`define RAM_TRACE_TICK $simtime()
`else
`timescale 1fs/1fs
`define RAM_TRACE_TICK $time
`endif
module ram_provenance_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(ram_provenance_tb.driven) begin
        drove_at=`RAM_TRACE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wr_en=%b,wr_addr=%b,wr_data=%b,req_valid=%b,req_gate=%b,req_addr=%b,req_tag=%b,rsp_ready=%b",
                 drove_at,ram_provenance_tb.rst_n,ram_provenance_tb.wr_en,ram_provenance_tb.wr_addr,ram_provenance_tb.wr_data,
                 ram_provenance_tb.req_valid,ram_provenance_tb.req_gate,ram_provenance_tb.req_addr,ram_provenance_tb.req_tag,ram_provenance_tb.rsp_ready);
    end
    always @(ram_provenance_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|flow|rsp_valid=%b|rsp_valid=%b",
                 drove_at,`RAM_TRACE_TICK,ram_provenance_tb.scene,ram_provenance_tb.expected_valid,ram_provenance_tb.rsp_valid);
endmodule
`undef RAM_TRACE_TICK
