`timescale 1ns/1ps
module ahb_switch_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");

    always @(ahb_switch_tb.drove) begin
        drove_at=$simtime();
        #0;
        $display("RTL_WAVE_DRIVE|%0d|HRESETn=%b,HADDR=%b,HTRANS=%b,S_HREADYOUT=%b,S_HRESP=%b,S0_HRDATA=%b,S1_HRDATA=%b",
            drove_at,ahb_switch_tb.HRESETn,ahb_switch_tb.HADDR,ahb_switch_tb.HTRANS,ahb_switch_tb.S_HREADYOUT,
            ahb_switch_tb.S_HRESP,ahb_switch_tb.S0_HRDATA,ahb_switch_tb.S1_HRDATA);
    end

    always @(ahb_switch_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|HSEL=%b,HREADY=%b,HRESP=%b,write_commit=%b|HSEL=%b,HREADY=%b,HRESP=%b,write_commit=%b",
            drove_at,$simtime(),ahb_switch_tb.scene,ahb_switch_tb.exp_sel,ahb_switch_tb.exp_response[1],
            ahb_switch_tb.exp_response[0],ahb_switch_tb.exp_commit,ahb_switch_tb.HSEL,ahb_switch_tb.HREADY,
            ahb_switch_tb.HRESP,ahb_switch_tb.write_commit);
        if (ahb_switch_tb.exp_data !== 32'hxxxxxxxx)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|HRDATA=%b|HRDATA=%b",
                drove_at,$simtime(),ahb_switch_tb.scene,ahb_switch_tb.exp_data,ahb_switch_tb.HRDATA);
    end
endmodule
