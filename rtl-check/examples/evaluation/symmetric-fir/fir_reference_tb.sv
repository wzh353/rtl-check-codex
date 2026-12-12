`timescale 1ns/1ps
module fir_reference_tb #(parameter integer WIDTH=8, EXHAUST=0);
    localparam integer LIMIT=1<<(WIDTH-1);
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg signed [WIDTH-1:0] in_sample=0;
    wire in_ready, out_valid;
    wire signed [WIDTH-1:0] out_sample;
    symmetric_fir #(.WIDTH(WIDTH)) dut(.*);

    // Score the direct convolution at input acceptance. Each enqueued answer
    // becomes eligible two cycles later, even when an older answer blocks it.
    integer history[0:3], answer[0:3], due[0:3];
    integer head=0, tail=0, count=0, cycle=0, received=0, retired=0, dropped=0;
    integer stalls=0, gaps=0, clip_hi=0, clip_lo=0, pos_half=0, neg_half=0, covered=0;
    reg [19:0] window=0;
    bit visited[0:(EXHAUST ? 1048575 : 0)];
    reg retry=0;

    task automatic tick(input bit reset_now, offer, take, input integer value);
        integer x, acc, magnitude, q, y;
        bit valid, space;
        rst=reset_now; in_valid=offer; out_ready=take; in_sample=value[WIDTH-1:0];
        #4;
        valid=(count!=0 && due[head]<=cycle);
        space=!reset_now && (count<2 || (valid && take));
        if (cycle>0 && {in_ready,out_valid} !== {space,valid})
            $fatal(1,"Reference control cycle=%0d expected=%b%b actual=%b%b",cycle,space,valid,in_ready,out_valid);
        if (valid && out_sample !== answer[head][WIDTH-1:0])
            $fatal(1,"Reference FIR width=%0d cycle=%0d expected=%0d actual=%0d",WIDTH,cycle,answer[head],out_sample);
        clk=1;
        #1;
        retry=offer && !space && !reset_now;
        if (reset_now) begin
            dropped=dropped+count; head=0; tail=0; count=0;
            history[0]=0; history[1]=0; history[2]=0; history[3]=0; window=0;
        end else begin
            if (valid && !take) stalls=stalls+1;
            if (!offer) gaps=gaps+1;
            if (valid && take) begin
                head=(head+1)%4; count=count-1; retired=retired+1;
            end
            if (offer && space) begin
                x=$signed(in_sample);
                acc=-x + 4*history[0] + 10*history[1] + 4*history[2] - history[3];
                magnitude=(acc<0) ? -acc : acc;
                if ((magnitude%16)==8) begin
                    if (acc<0) neg_half=neg_half+1; else pos_half=pos_half+1;
                end
                q=(magnitude+7+((magnitude/16)%2))/16;
                y=(acc<0) ? -q : q;
                if (y>=LIMIT) begin y=LIMIT-1; clip_hi=clip_hi+1; end
                if (y< -LIMIT) begin y=-LIMIT; clip_lo=clip_lo+1; end
                history[3]=history[2]; history[2]=history[1]; history[1]=history[0]; history[0]=x;
                answer[tail]=y; due[tail]=cycle+2; tail=(tail+1)%4;
                count=count+1; received=received+1;
                if (EXHAUST) begin
                    window={window[15:0],in_sample[3:0]};
                    if (received>=5) begin
                        if (visited[window]) $fatal(1,"Repeated five-sample window %h",window);
                        visited[window]=1;
                        covered=covered+1;
                    end
                end
            end
        end
        cycle=cycle+1;
        #5; clk=0;
    endtask

    integer i,j,seed;
    reg [31:0] prng;
    reg [19:0] code;
    initial begin
        tick(1,0,0,0);
        if (EXHAUST) begin
            if (WIDTH!=4) $fatal(1,"Exhaustive run requires WIDTH=4");
            repeat (5) tick(0,1,1,0);
            code=1;
            for (i=0;i<1048575;i=i+1) begin
                tick(0,1,1,code[3:0]);
                for (j=0;j<4;j=j+1) code={code[18:0],code[19]^code[2]};
            end
            if (covered!=1048576 || code!=1) $fatal(1,"Missing input windows");
        end else begin
            if (!$value$plusargs("FIR_SEED=%d",seed)) $fatal(1,"Missing seed");
            prng=seed;
            tick(0,1,0,-LIMIT); tick(0,1,0,LIMIT-1); tick(1,0,0,0);
            tick(0,1,1,-LIMIT); repeat (3) tick(0,1,1,LIMIT-1); tick(0,1,1,-LIMIT);
            tick(0,1,1,LIMIT-1); repeat (3) tick(0,1,1,-LIMIT); tick(0,1,1,LIMIT-1);
            for (i=0;i<2048;i=i+1) begin
                prng=prng*32'd1664525+32'd1013904223;
                tick(i==799 || i==1507,retry || prng[31:29]!=0,prng[25:24]!=0,
                     retry ? in_sample : prng[WIDTH+4:5]);
            end
            if (!stalls || !gaps || dropped<2) $fatal(1,"Missing stalls, gaps or reset coverage");
        end
        repeat (3) tick(0,0,1,0);
        if (count || retired+dropped!=received || !clip_hi || !clip_lo || !pos_half || !neg_half)
            $fatal(1,"Incomplete FIR coverage");
        $display("FIR_REF width=%0d windows=%0d accepted=%0d retired=%0d discarded=%0d stalls=%0d gaps=%0d clip=%0d/%0d half=%0d/%0d",
            WIDTH,covered,received,retired,dropped,stalls,gaps,clip_hi,clip_lo,pos_half,neg_half);
        $display("FIR_REFERENCE_PASS");
        $finish;
    end
endmodule
