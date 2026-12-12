`timescale 1ns/1ps
module fifo_smoke_tb;
    reg wclk=0,rclk=0,rst_n=1,wreq=0,rreq=0;
    reg [7:0] wdata=8'hA6;
    wire wfull,rempty;
    wire [7:0] rdata;
    async_fifo4 dut(.*);
    task w(input bit put);wreq=put;#1;wclk=1;#1;wclk=0;endtask
    task r(input bit get);rreq=get;#1;rclk=1;#1;rclk=0;endtask
    initial begin
        #1;rst_n=0;#1;rst_n=1;
        if({wfull,rempty}!==2'b01) $fatal(1,"reset flags");
        w(1);repeat(4) r(0);
        if(rempty!==0) $fatal(1,"missing write");
        r(1);repeat(4)r(0);repeat(4)w(0);
        if({wfull,rempty}!==2'b01 || rdata!==8'hA6) $fatal(1,"one-word round trip");
        $display("ONE_WORD A6");$display("RTL_CHECK_PASS");$finish;
    end
endmodule
