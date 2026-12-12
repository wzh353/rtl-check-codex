`timescale 1ns/1ps
// Every reachable numerator, with one five-sample witness per target.
// Exercise only ports. The independent model also checks all intervening samples.
module fir_sums_tb #(parameter integer WIDTH = 8);
    localparam integer HALF = 1 << (WIDTH-1);
    localparam integer LO = -HALF, HI = HALF-1, SPAN = HI-LO;
    localparam integer FIRST = 18*LO-2*HI, LAST = 18*HI-2*LO;
    localparam integer TARGETS = LAST-FIRST+1;

    reg clk=0, rst=1, in_valid=0, out_ready=1;
    reg signed [WIDTH-1:0] in_sample=0;
    wire in_ready, out_valid;
    wire signed [WIDTH-1:0] out_sample;
    symmetric_fir #(.WIDTH(WIDTH)) dut(.*);

    integer cycle=0, accepted=0, retired=0, covered=0;
    integer d1=0, d2=0, d3=0, d4=0, previous_sum, due_sum;
    integer low_clips=0, high_clips=0, negative_ties=0, positive_ties=0;
    longint signed weighted=0;
    time first_at, last_at;

    task automatic tick(input bit offer, input integer x);
        integer raw, mag, q, y;
        reg due;
        begin
            if (x < LO || x > HI) $fatal(1,"Out-of-range witness W=%0d x=%0d", WIDTH,x);
            in_valid=offer;
            in_sample=x[WIDTH-1:0];
            #5;
            // Check the stable signals at the instant before this rising edge.
            due=(cycle>=2 && retired<accepted);
            if ($time != 15+10*cycle || in_ready !== 1'b1 || out_valid !== due)
                $fatal(1,"Bad handshake W=%0d tick=%0d ns ready=%b valid=%b expected_valid=%b",
                       WIDTH,$time,in_ready,out_valid,due);
            if (due) begin
                // Round the magnitude by quotient and remainder, then restore sign.
                mag=(due_sum<0) ? -due_sum : due_sum;
                q=mag/16;
                if ((mag%16)>8 || ((mag%16)==8 && (q%2)==1)) q=q+1;
                y=(due_sum<0) ? -q : q;
                // Only the fifth output of a group is a target. Check the
                // four intervening outputs too, even during the final drain.
                if (retired%5==4) begin
                    if (due_sum !== FIRST+covered)
                        $fatal(1,"Output sequence W=%0d sum=%0d target=%0d",WIDTH,due_sum,FIRST+covered);
                    if (y>HI) high_clips=high_clips+1;
                    if (y<LO) low_clips=low_clips+1;
                    if (mag%16==8) begin
                        if (due_sum<0) negative_ties=negative_ties+1;
                        else positive_ties=positive_ties+1;
                    end
                    if (!covered) first_at=$time;
                    last_at=$time;
                    covered=covered+1;
                    weighted=weighted+$signed(out_sample)*covered;
                end
                if (y>HI) y=HI;
                if (y<LO) y=LO;
                if ($time != 35+10*retired || out_sample !== y[WIDTH-1:0])
                    $fatal(1,"Wrong output W=%0d ordinal=%0d tick=%0d ns sum=%0d expected=%0d actual=%0d",
                           WIDTH,retired,$time,due_sum,y,out_sample);
                retired=retired+1;
            end
            due_sum=previous_sum;
            if (offer) begin
                raw=-x+4*d1+10*d2+4*d3-d4;
                if (accepted%5==4 && raw !== FIRST+accepted/5)
                    $fatal(1,"Witness W=%0d sum=%0d target=%0d",WIDTH,raw,FIRST+accepted/5);
                previous_sum=raw;
                d4=d3; d3=d2; d2=d1; d1=x;
                accepted=accepted+1;
            end
            clk=1;
            #5;
            clk=0;
            cycle=cycle+1;
        end
    endtask

    function integer limit(input integer v);
        limit=(v>SPAN) ? SPAN : v;
    endfunction

    integer n, left, a, b, c, d, e;
    initial begin
        if (WIDTH<4 || WIDTH>12) $fatal(1,"Expected 4 <= WIDTH <= 12");
        #5;
        if (in_ready !== 1'b0) $fatal(1,"Input ready during reset");
        clk=1;
        #5;
        clk=0; rst=0;

        // Start at [HI,LO,LO,LO,HI]. Spend the difference on weights
        // 10,4,4,1,1. Reducing the endpoint samples increases the sum.
        for (n=FIRST; n<=LAST; n=n+1) begin
            left=n-FIRST;
            c=limit(left/10); left=left-10*c;
            b=limit(left/4);  left=left-4*b;
            d=limit(left/4);  left=left-4*d;
            a=limit(left);    e=left-a;
            tick(1,HI-a);
            tick(1,LO+b);
            tick(1,LO+c);
            tick(1,LO+d);
            tick(1,HI-e);
        end
        // Drain the two slots and check a further idle edge for surplus data.
        repeat (2) tick(0,0);
        if (first_at !== 75 || last_at !== 25+50*TARGETS || retired != accepted)
            $fatal(1,"Missing final transfer W=%0d first=%0d last=%0d retired=%0d",
                   WIDTH,first_at,last_at,retired);
        tick(0,0);
        if (covered!=TARGETS || accepted!=5*TARGETS ||
            !low_clips || !high_clips || !negative_ties || !positive_ties)
            $fatal(1,"Incomplete numerator sweep W=%0d",WIDTH);
        $display("SUMS_PASS width=%0d min=%0d max=%0d targets=%0d accepted=%0d retired=%0d first_ns=%0d last_ns=%0d clip_lo=%0d clip_hi=%0d tie_neg=%0d tie_pos=%0d weighted=%0d",
                 WIDTH,FIRST,LAST,covered,accepted,retired,first_at,last_at,low_clips,high_clips,
                 negative_ties,positive_ties,weighted);
        $finish;
    end
endmodule
