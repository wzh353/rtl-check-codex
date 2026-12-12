`timescale 1ns/1ps
module flags_model_tb;
    reg wclk=0, rclk=0, rst_n=1, wreq=0, rreq=0;
    reg [7:0] wdata = 0;
    wire wfull, rempty;
    wire [7:0] rdata;
    async_fifo4 dut(.*);

    // Monotonic counters provide an oracle independent of the DUT Gray code.
    integer writes, reads;
    integer read_age1, read_age2, write_age1, write_age2;
    integer stamp=0, checks=0, both=0, full_stalls=0, empty_stalls=0, wrap_w=0, wrap_r=0;
    reg expected_full, expected_empty;
    reg [7:0] queue [0:3];
    reg [7:0] last_word;

    task automatic reset;
        #1; rst_n=0;
        #1; rst_n=1;
        writes=0; reads=0;
        read_age1=0; read_age2=0;
        write_age1=0; write_age2=0;
        last_word=0; expected_full=0; expected_empty=1;
        if (wfull !== 0 || rempty !== 1 || rdata !== 0)
            $fatal(1,"wrong reset outputs");
    endtask

    task automatic step(input bit write_clock, input bit read_clock, input bit offer, input bit take);
        integer next_writes, next_reads;
        bit put, get;
        wreq=offer; rreq=take;
        stamp=stamp+1;
        wdata=(stamp*29+7)%256;
        put=write_clock && offer && !expected_full;
        get=read_clock && take && !expected_empty;
        if (get && writes==reads) $fatal(1,"reference underflow");
        if (put && writes-reads>=4) $fatal(1,"reference overflow");
        if (write_clock && offer && expected_full) full_stalls=full_stalls+1;
        if (read_clock && take && expected_empty) empty_stalls=empty_stalls+1;
        if (get) last_word=queue[reads%4];
        if (put) queue[writes%4]=wdata;
        next_writes=writes+put;
        next_reads=reads+get;
        if (write_clock) begin
            expected_full=(next_writes-read_age2==4);
            read_age2=read_age1;
            read_age1=reads;
        end
        if (read_clock) begin
            expected_empty=(write_age2==next_reads);
            write_age2=write_age1;
            write_age1=writes;
        end
        if (put && next_writes%4==0) wrap_w=wrap_w+1;
        if (get && next_reads%4==0) wrap_r=wrap_r+1;
        #1; {wclk,rclk}={write_clock,read_clock};
        #1;
        if (wfull !== expected_full)
            $fatal(1,"write flag wr=%0d rd=%0d expected=%b actual=%b",next_writes,next_reads,expected_full,wfull);
        if (rempty !== expected_empty)
            $fatal(1,"read flag wr=%0d rd=%0d expected=%b actual=%b",next_writes,next_reads,expected_empty,rempty);
        if (rdata !== last_word)
            $fatal(1,"payload rd=%0d expected=%h actual=%h",next_reads,last_word,rdata);
        {wclk,rclk}=0;
        writes=next_writes;
        reads=next_reads;
        checks=checks+1;
        if (write_clock && read_clock) both=both+1;
    endtask

    integer phase, k, mode;
    reg [2:0] release_empty, release_full;
    initial begin
        reset();
        repeat(4) step(1,0,1,0);
        if (!wfull) $fatal(1,"four accepted writes must fill the FIFO");
        step(1,0,1,0);
        for (k=0;k<3;k=k+1) begin
            step(0,1,0,0);
            release_empty[2-k]=rempty;
        end
        step(0,1,0,1);
        for (k=0;k<3;k=k+1) begin
            step(1,0,0,0);
            release_full[2-k]=wfull;
        end
        repeat(3) step(0,1,0,1);
        step(0,1,0,1);
        if (release_empty !== 3'b110 || release_full !== 3'b110 || writes!=4 || reads!=4 || !rempty)
            $fatal(1,"flag release campaign");
        $display("BOUNDARY WORDS 4 WRITES 4 READS REMPTY_AFTER_WRITE %03b WFULL_AFTER_READ %03b",release_empty,release_full);
        for (phase=0;phase<32;phase=phase+1) begin
            reset();
            for (k=0;k<112;k=k+1) begin
                mode=(k+phase)%7;
                step(mode!=0 && mode!=1, mode!=4 && mode!=5, ((k*3+phase)%11)<8, ((k+phase*5)%9)<7);
            end
        end
        if (checks!=3600 || both<1000 || wrap_w<100 || wrap_r<100 || full_stalls<100 || empty_stalls<100)
            $fatal(1,"insufficient coverage checks=%0d both=%0d",checks,both);
        $display("FLAG_HISTORIES 32 CHECKS %0d COINCIDENT %0d WRITE_WRAPS %0d READ_WRAPS %0d FULL_STALLS %0d EMPTY_STALLS %0d",
            checks,both,wrap_w,wrap_r,full_stalls,empty_stalls);
        $display("FLAGS_VALIDATED");
        $finish;
    end
endmodule
