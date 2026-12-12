`timescale 1ns/1ps
module axil_observer;
    time drove_at;
    string response;
    initial $display("RTL_WAVE_SEED|none");
    always @(axil_tb.drove) begin
        drove_at=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,awvalid=%b,awaddr=%b,wvalid=%b,wdata=%b,wstrb=%b,bready=%b",
            drove_at,axil_tb.rst_n,axil_tb.awvalid,axil_tb.awaddr,axil_tb.wvalid,axil_tb.wdata,axil_tb.wstrb,axil_tb.bready);
    end
    always @(axil_tb.checked) begin
        if (axil_tb.exp_b) response=$sformatf(",bresp=%b",axil_tb.exp_resp);
        else response="";
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|edge|awready=%b,wready=%b,bvalid=%b,reg0=%b,reg1=%b%s|awready=%b,wready=%b,bvalid=%b,reg0=%b,reg1=%b,bresp=%b",
            drove_at,$simtime(),axil_tb.scene,axil_tb.exp_aw,axil_tb.exp_w,axil_tb.exp_b,axil_tb.exp0,axil_tb.exp1,response,
            axil_tb.awready,axil_tb.wready,axil_tb.bvalid,axil_tb.reg0,axil_tb.reg1,axil_tb.bresp);
    end
endmodule
