`timescale 1ns/1ps
module ahb_retarget_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(ahb_retarget_tb.drove) begin
        drove_at=$simtime();
        #0;
        $display("RTL_WAVE_DRIVE|%0d|HRESETn=%b,HADDR=%b,HTRANS=%b,S_HREADYOUT=%b,S_HRESP=%b,S0_HRDATA=%b,S1_HRDATA=%b",
            drove_at,ahb_retarget_tb.HRESETn,ahb_retarget_tb.HADDR,ahb_retarget_tb.HTRANS,ahb_retarget_tb.S_HREADYOUT,
            ahb_retarget_tb.S_HRESP,ahb_retarget_tb.S0_HRDATA,ahb_retarget_tb.S1_HRDATA);
    end

    always @(ahb_retarget_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|HSEL=%b,HREADY=%b,HRESP=%b|HSEL=%b,HREADY=%b,HRESP=%b",
            drove_at,$simtime(),ahb_retarget_tb.scene,ahb_retarget_tb.exp_select,ahb_retarget_tb.exp_response[1],
            ahb_retarget_tb.exp_response[0],ahb_retarget_tb.HSEL,ahb_retarget_tb.HREADY,ahb_retarget_tb.HRESP);
        if (ahb_retarget_tb.exp_data !== 32'hxxxxxxxx)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|HRDATA=%b|HRDATA=%b",
                drove_at,$simtime(),ahb_retarget_tb.scene,ahb_retarget_tb.exp_data,ahb_retarget_tb.HRDATA);
    end
endmodule
