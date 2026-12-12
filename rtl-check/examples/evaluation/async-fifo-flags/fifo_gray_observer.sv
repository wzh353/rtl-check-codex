`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module fifo_gray_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(fifo_gray_tb.driven) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,wreq=%b,rreq=%b,wdata=%b",
                 drive_tick,fifo_gray_tb.rst_n,fifo_gray_tb.wreq,fifo_gray_tb.rreq,fifo_gray_tb.wdata);
    end
    always @(fifo_gray_tb.write_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|write|wfull=%b,wb=%b,wgray=%b,rg1=%b,rg2=%b|wfull=%b,wb=%b,wgray=%b,rg1=%b,rg2=%b",
                 drive_tick,$time,fifo_gray_tb.scene,
                 fifo_gray_tb.full_ref,fifo_gray_tb.writes[2:0],fifo_gray_tb.wp,fifo_gray_tb.rs1,fifo_gray_tb.rs2,
                 fifo_gray_tb.wfull,fifo_gray_tb.dut.wb,fifo_gray_tb.dut.wgray,fifo_gray_tb.dut.rg1,fifo_gray_tb.dut.rg2);
    always @(fifo_gray_tb.read_checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|read|rempty=%b,rb=%b,rgray=%b,wg1=%b,wg2=%b,rdata=%b|rempty=%b,rb=%b,rgray=%b,wg1=%b,wg2=%b,rdata=%b",
                 drive_tick,$time,fifo_gray_tb.scene,
                 fifo_gray_tb.empty_ref,fifo_gray_tb.reads[2:0],fifo_gray_tb.rp,fifo_gray_tb.ws1,fifo_gray_tb.ws2,fifo_gray_tb.held,
                 fifo_gray_tb.rempty,fifo_gray_tb.dut.rb,fifo_gray_tb.dut.rgray,fifo_gray_tb.dut.wg1,fifo_gray_tb.dut.wg2,fifo_gray_tb.rdata);
endmodule
