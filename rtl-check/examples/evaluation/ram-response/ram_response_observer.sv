`ifdef __ICARUS__
`define RAM_TICK $simtime()
`else
`timescale 1fs/1fs
`define RAM_TICK $time
`endif
module ram_response_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(ram_response_tb.driven) begin
        drive_tick=`RAM_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wr_en=%b,wr_addr=%b,wr_data=%b,req_valid=%b,req_addr=%b,req_tag=%b,rsp_ready=%b",
                 drive_tick,ram_response_tb.rst_n,ram_response_tb.wr_en,ram_response_tb.wr_addr,ram_response_tb.wr_data,
                 ram_response_tb.req_valid,ram_response_tb.req_addr,ram_response_tb.req_tag,ram_response_tb.rsp_ready);
    end
    always @(ram_response_tb.checked) begin
        if (ram_response_tb.expected_flow[0])
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|response|req_ready=%b,rsp_valid=1,rsp_data=%b,rsp_tag=%b|req_ready=%b,rsp_valid=%b,rsp_data=%b,rsp_tag=%b",
                     drive_tick,`RAM_TICK,ram_response_tb.scene,ram_response_tb.expected_flow[1],ram_response_tb.expected_data,
                     ram_response_tb.expected_tag,ram_response_tb.req_ready,ram_response_tb.rsp_valid,ram_response_tb.rsp_data,ram_response_tb.rsp_tag);
        else
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|response|req_ready=%b,rsp_valid=0,rsp_data=????????????????,rsp_tag=????|req_ready=%b,rsp_valid=%b,rsp_data=%b,rsp_tag=%b",
                     drive_tick,`RAM_TICK,ram_response_tb.scene,ram_response_tb.expected_flow[1],
                     ram_response_tb.req_ready,ram_response_tb.rsp_valid,ram_response_tb.rsp_data,ram_response_tb.rsp_tag);
    end
endmodule
`undef RAM_TICK
