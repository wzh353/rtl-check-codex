`timescale 1ns/1ps
module fifo_boundary_tb;
    reg wclk=0, rclk=0, rst_n=1, wreq=0, rreq=0;
    reg [7:0] wdata=0;
    wire wfull, rempty;
    wire [7:0] rdata;
    async_fifo4 dut(.*);
    task automatic write_edge(input bit request, input [7:0] word);
        wreq=request; wdata=word;
        #1; wclk=1; #1; wclk=0;
    endtask
    task automatic read_edge(input bit request);
        rreq=request;
        #1; rclk=1; #1; rclk=0;
    endtask
    reg [2:0] empty_release, full_release;
    integer entered, taken, i;
    initial begin
        #1; rst_n=0; #1; rst_n=1;
        for(entered=1;entered<=4;entered=entered+1) begin
            write_edge(1,8'h10+8'(entered));
            if(wfull!==(entered==4)) $fatal(1,"four-word fill accepted=%0d expected_full=%b actual=%b",entered,entered==4,wfull);
        end
        write_edge(1,8'hFF);
        if(wfull!==1) $fatal(1,"blocked write cleared full");
        for(i=0;i<3;i=i+1) begin
            read_edge(0); empty_release[2-i]=rempty;
            if(rempty!==(i<2)) $fatal(1,"empty release edge=%0d expected=%b actual=%b",i+1,i<2,rempty);
        end
        for(taken=1;taken<=4;taken=taken+1) begin
            read_edge(1);
            if(rdata!==(8'h10+8'(taken))) $fatal(1,"drain[%0d] expected=%h actual=%h",taken,8'h10+8'(taken),rdata);
            if(rempty!==(taken==4)) $fatal(1,"four-word drain accepted=%0d expected_empty=%b actual=%b",taken,taken==4,rempty);
            if(taken==1) for(i=0;i<3;i=i+1) begin
                write_edge(0,0); full_release[2-i]=wfull;
                if(wfull!==(i<2)) $fatal(1,"full release edge=%0d expected=%b actual=%b",i+1,i<2,wfull);
            end
        end
        read_edge(1);
        if(rempty!==1 || rdata!==8'h14) $fatal(1,"blocked read changed empty state or output");
        $display("FIFO_BOUNDARY REMPTY_AFTER_WRITE %03b WFULL_AFTER_READ %03b",empty_release,full_release);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
