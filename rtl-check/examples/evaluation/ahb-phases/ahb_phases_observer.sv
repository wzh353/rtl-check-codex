`timescale 1ns/1ps
module ahb_phases_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(ahb_phases_tb.drove) begin
        drove_at=$simtime();
        #0; // Read HREADY after the continuous assignment settles on the drive tick.
        $display("RTL_WAVE_DRIVE|%0d|HRESETn=%b,HSEL=%b,HTRANS=%b,HADDR=%b,HWRITE=%b,HWDATA=%b,HREADY=%b",
            drove_at,ahb_phases_tb.HRESETn,ahb_phases_tb.HSEL,ahb_phases_tb.HTRANS,ahb_phases_tb.HADDR,
            ahb_phases_tb.HWRITE,ahb_phases_tb.HWDATA,ahb_phases_tb.HREADY);
    end
    always @(ahb_phases_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|HREADYOUT=%b,write_commit=%b,HRESP=0|HREADYOUT=%b,write_commit=%b,HRESP=%b",
            drove_at,$simtime(),ahb_phases_tb.scene,ahb_phases_tb.exp_readyout,ahb_phases_tb.exp_commit,
            ahb_phases_tb.HREADYOUT,ahb_phases_tb.write_commit,ahb_phases_tb.HRESP);
        if (ahb_phases_tb.exp_data !== 32'hxxxxxxxx)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|HRDATA=%b|HRDATA=%b",
                drove_at,$simtime(),ahb_phases_tb.scene,ahb_phases_tb.exp_data,ahb_phases_tb.HRDATA);
    end
endmodule
