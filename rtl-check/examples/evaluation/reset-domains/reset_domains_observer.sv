`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module reset_domains_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(reset_domains_tb.drove) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|arst_n=%b,aclk=%b,bclk=%b,a_data=%b,b_data=%b",
                 drive_tick,reset_domains_tb.arst_n,reset_domains_tb.aclk,reset_domains_tb.bclk,
                 reset_domains_tb.a_data,reset_domains_tb.b_data);
    end
    always @(reset_domains_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|state|a_reset_n=%b,b_reset_n=%b,a_q=%b,b_q=%b,a_ok=%b|a_reset_n=%b,b_reset_n=%b,a_q=%b,b_q=%b,a_ok=%b",
                 drive_tick,$time,reset_domains_tb.scene,
                 reset_domains_tb.expected[3],reset_domains_tb.expected[2],reset_domains_tb.expected[1],
                 reset_domains_tb.expected[0],reset_domains_tb.expected[3],
                 reset_domains_tb.a_reset_n,reset_domains_tb.b_reset_n,
                 reset_domains_tb.a_q,reset_domains_tb.b_q,reset_domains_tb.a_ok);
endmodule
