`timescale 1ns/1ps
module history_tb #(parameter integer WIDTH=8,RATE=5,DELAY=2,STAGES=3);
    localparam Q=WIDTH+$clog2((RATE*DELAY)**STAGES), BOX=RATE*DELAY;
    localparam TAPS=STAGES*(BOX-1)+1, WORDS=2048;
    reg clk=0,rst=1,in_valid=0,out_ready=0;
    reg signed [WIDTH-1:0] in_sample=0;
    wire in_ready,out_valid;
    wire signed [Q-1:0] out_sample;
    cic_stream #(.WIDTH(WIDTH),.RATE(RATE),.DELAY(DELAY),.STAGES(STAGES)) dut(.*);
    always #7 clk=~clk;
    integer kernel[0:TAPS-1],past[0:TAPS-1];
    integer n=0,m=0,cycles=0,dropped=0,partial=0,stalls=0,idles=0,simultaneous=0;
    reg pending=0,keep_offer=0,initialized=0;
    reg signed [Q-1:0] answer=0;

    task automatic check_edge(input reg reset_level,offer,ready, input reg signed [WIDTH-1:0] value);
        integer i,dot;
        reg ready_expected;
        @(negedge clk); {rst,in_valid,out_ready,in_sample}={reset_level,offer,ready,value};
        @(posedge clk);
        ready_expected=!pending || ready;
        if (initialized && !rst) begin
            if (out_valid!==pending || in_ready!==ready_expected)
                $fatal(1,"History control at input=%0d output=%0d",n,m);
            if (pending && out_sample!==answer)
                $fatal(1,"History FIR N=%0d M=%0d R=%0d input=%0d output=%0d expected=%0d actual=%0d",
                       STAGES,DELAY,RATE,n,m,$signed(answer),$signed(out_sample));
        end
        if (rst) begin
            if (pending) dropped=dropped+1;
            if (n%RATE!=0) partial=partial+1;
            pending=0;keep_offer=0;n=0;m=0;
            for (i=0;i<TAPS;i=i+1) past[i]=0;
        end else begin
            keep_offer=offer && !ready_expected;
            if (!offer) idles=idles+1;
            if (pending && !ready) stalls=stalls+1;
            if (pending && ready && offer && ready_expected) simultaneous=simultaneous+1;
            if (pending && ready) begin m=m+1;pending=0; end
            if (offer && ready_expected) begin
                for (i=TAPS-1;i>0;i=i-1) past[i]=past[i-1];
                past[0]=$signed(value);n=n+1;
                if (n%RATE==0) begin
                    dot=0;
                    for (i=0;i<TAPS;i=i+1) dot=dot+kernel[i]*past[i];
                    answer=dot; pending=1;
                end
            end
        end
        initialized=1;cycles=cycles+1;
    endtask

    reg [31:0] schedule=32'h39c141e5;
    reg offer,ready;
    reg signed [WIDTH-1:0] next_value;
    integer i,j,k,stage,gain;
    initial begin
        for (i=0;i<TAPS;i=i+1) kernel[i]=(i==0);
        for (stage=0;stage<STAGES;stage=stage+1)
            for (i=TAPS-1;i>=0;i=i-1) begin
                k=0;
                for (j=0;j<BOX && j<=i;j=j+1) k=k+kernel[i-j];
                kernel[i]=k;
            end
        gain=0;for(i=0;i<TAPS;i=i+1)gain=gain+kernel[i];
        if(gain!=BOX**STAGES) $fatal(1,"Reference kernel has wrong DC gain");
        check_edge(1,0,1,0);
        repeat (RATE) check_edge(0,1,1,7);
        repeat (3) check_edge(0,0,0,0);
        check_edge(1,0,0,0);
        if (RATE>1) begin
            repeat (RATE-1) check_edge(0,1,1,-5);
            check_edge(1,0,1,0);
        end
        while (n<WORDS || pending) begin
            schedule=schedule*32'd1664525+32'd1013904223;
            offer=n<WORDS && (keep_offer || schedule[30:28]!=0);
            ready=(cycles%19<14) && schedule[25:23]!=1;
            if (n<1200) next_value=(1<<(WIDTH-1))-1;
            else if (n<1800) next_value=-(1<<(WIDTH-1));
            else next_value=n*103+(n>>2);
            check_edge(0,offer,ready,offer ? next_value : {WIDTH{1'bx}});
            if(cycles>WORDS*20) $fatal(1,"Independent history cannot drain");
        end
        if (m!=WORDS/RATE || dropped!=1 || partial!=(RATE>1) || stalls<20 || idles<20 || simultaneous<20)
            $fatal(1,"Incomplete FIR history");
        $display("CIC_HISTORY N=%0d M=%0d R=%0d gain=%0d bits=%0d accepted=%0d retired=%0d dropped=%0d partial=%0d stalled=%0d idle=%0d",
                 STAGES,DELAY,RATE,gain,Q,n,m,dropped,partial,stalls,idles);
        $display("HISTORY_PASS");$finish;
    end
endmodule
