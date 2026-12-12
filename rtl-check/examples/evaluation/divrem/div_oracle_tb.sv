`timescale 1ns/1ps
// Independent black-box checker. The three ordinary-case conditions uniquely
// determine truncation toward zero, even when the divisor is negative.
module div_oracle_tb #(parameter integer WIDTH=8);
    localparam [WIDTH-1:0] MINIMUM={1'b1,{(WIDTH-1){1'b0}}};
    localparam [WIDTH-1:0] ONES={WIDTH{1'b1}};
    localparam integer FULL=2*WIDTH+2;

    function automatic [8*16-1:0] violation(
        input mode, input [WIDTH-1:0] a,b,q,r);
        reg signed [FULL-1:0] aw,bw,qw,rw,reconstructed;
        reg [FULL-1:0] abs_b,abs_r;
        begin
            violation=0;
            if ((^{mode,a,b,q,r})===1'bx) violation="unknown";
            else if (b==0) begin
                if (q!=ONES || r!=a) violation="divide_by_zero";
            end else if (mode && a==MINIMUM && b==ONES) begin
                if (q!=MINIMUM || r!=0) violation="overflow";
            end else begin
                // Widen each operand before multiplying, including unsigned
                // operands with their MSB set. A narrow product can wrap.
                aw={{(FULL-WIDTH){mode && a[WIDTH-1]}},a};
                bw={{(FULL-WIDTH){mode && b[WIDTH-1]}},b};
                qw={{(FULL-WIDTH){mode && q[WIDTH-1]}},q};
                rw={{(FULL-WIDTH){mode && r[WIDTH-1]}},r};
                reconstructed=bw*qw+rw;
                abs_b=(bw<0) ? -bw : bw;
                abs_r=(rw<0) ? -rw : rw;
                if (reconstructed!==aw) violation="identity";
                else if (abs_r>=abs_b) violation="range";
                else if (rw!=0 && (rw<0)!=(aw<0)) violation="sign";
            end
        end
    endfunction

    reg clk=0, rst=1, in_valid=0, signed_mode=0, out_ready=0;
    reg [WIDTH-1:0] dividend=0, divisor=0;
    wire in_ready, out_valid;
    wire [WIDTH-1:0] quotient, remainder;
    divrem #(.WIDTH(WIDTH)) dut(.*);

    reg mode;
    reg [WIDTH-1:0] a,b,held_q,held_r;
    integer age=-1, cycles=0, requested=0, accepted=0, delivered=0;
    integer cancelled=0, stalls=0, zeros=0, overflow_count=0, signed_count=0;
    task automatic tick;
        reg [8*16-1:0] reason;
        reg first_valid;
        begin
            #1;
            if (in_ready!==(!rst && age<0) || (!rst && out_valid!==(age==WIDTH)))
                $fatal(1,"DIV_ORACLE_PRE cycle=%0d age=%0d ready=%b valid=%b",cycles,age,in_ready,out_valid);
            if (!rst && age==WIDTH && {quotient,remainder}!=={held_q,held_r})
                $fatal(1,"DIV_ORACLE_HOLD pre cycle=%0d",cycles);
            first_valid=!rst && age==WIDTH-1;
            clk=1;
            cycles=cycles+1;
            if (rst) begin
                if (age>=0) cancelled=cancelled+1;
                age=-1;
            end else if (age<0) begin
                if (in_valid) begin
                    mode=signed_mode; a=dividend; b=divisor;
                    accepted=accepted+1;
                    age=0;
                end
            end else if (age<WIDTH) age=age+1;
            else if (out_ready) begin
                delivered=delivered+1;
                if (mode) signed_count=signed_count+1;
                if (b==0) zeros=zeros+1;
                if (mode && a==MINIMUM && b==ONES) overflow_count=overflow_count+1;
                age=-1;
            end else stalls=stalls+1;
            #1;
            if (in_ready!==(!rst && age<0) || out_valid!==(age==WIDTH))
                $fatal(1,"DIV_ORACLE_POST cycle=%0d age=%0d ready=%b valid=%b",cycles,age,in_ready,out_valid);
            if (first_valid) begin
                reason=violation(mode,a,b,quotient,remainder);
                if (reason!=0)
                    $fatal(1,"DIV_ORACLE_RESULT %0s width=%0d signed=%b a=%h b=%h q=%h r=%h",reason,WIDTH,mode,a,b,quotient,remainder);
                held_q=quotient; held_r=remainder;
            end else if (age==WIDTH && {quotient,remainder}!=={held_q,held_r})
                $fatal(1,"DIV_ORACLE_HOLD post cycle=%0d",cycles);
            #1; clk=0;
        end
    endtask

    // Reset while computing, on the final iteration, or after presenting a
    // result. A simultaneous ready must not retire a cancelled transaction.
    task automatic cancel_at(input integer delay_edges, input ready);
        begin
            in_valid=1; signed_mode=1; dividend=MINIMUM; divisor=3;
            out_ready=0; tick();
            in_valid=0; signed_mode=0; dividend=0; divisor=0;
            repeat(delay_edges) tick();
            rst=1; in_valid=1; out_ready=ready; tick();
            rst=0; in_valid=0; out_ready=1;
            repeat(WIDTH+2) tick();
        end
    endtask
    task automatic retire;
        integer wait_edges;
        begin
            if (age==0) begin
                wait_edges=(requested[4:0]==1) ? 3 : 0;
                out_ready=(wait_edges==0);
                repeat(WIDTH) tick();
                repeat(wait_edges) tick();
                out_ready=1; tick();
            end
        end
    endtask
    task automatic offer(input use_sign, input [WIDTH-1:0] x,y);
        begin
            // The next request is held through backpressure until accepted.
            in_valid=1; signed_mode=use_sign; dividend=x; divisor=y;
            retire();
            requested=requested+1;
            tick();
        end
    endtask

    function automatic [63:0] advance(input [63:0] old_state);
        reg [63:0] v;
        begin
            v=old_state^(old_state<<13);
            v=v^(v>>7);
            advance=v^(v<<17);
        end
    endfunction
    localparam [63:0] SEED=64'h9c51_47eb_7d5a_1083;
    reg [63:0] rng=SEED;
    reg [WIDTH-1:0] bounds[0:15],xrand,yrand;
    integer i,j,directed,random_count=0;
    initial begin
        if (WIDTH<2 || WIDTH>64) $fatal(1,"WIDTH must be in 2..64");
        repeat(2) tick(); rst=0;
        cancel_at(0,0); cancel_at(WIDTH-1,1);
        cancel_at(WIDTH,1); cancel_at(WIDTH+3,0);
        if (WIDTH<=8) begin
            for (i=0;i<(1<<WIDTH);i=i+1)
                for (j=0;j<(1<<WIDTH);j=j+1) begin
                    offer(0,i,j); offer(1,i,j);
                end
            directed=requested;
        end else begin
            bounds[0]=0; bounds[1]=1; bounds[2]=ONES; bounds[3]=2;
            bounds[4]=-2; bounds[5]=3; bounds[6]=-3; bounds[7]=7;
            bounds[8]=-7; bounds[9]=MINIMUM; bounds[10]=MINIMUM+1;
            bounds[11]=MINIMUM-1; bounds[12]=MINIMUM-2;
            // At WIDTH=64 these include 2^53+1 and 2^53+3.
            bounds[13]=(64'd1 << ((WIDTH>=55) ? 53 : WIDTH-3))+1;
            bounds[14]=bounds[13]+2; bounds[15]=-4;
            for (i=0;i<16;i=i+1)
                for (j=0;j<16;j=j+1) begin
                    offer(0,bounds[i],bounds[j]); offer(1,bounds[i],bounds[j]);
                end
            directed=requested;
            for (i=0;i<2048;i=i+1) begin
                rng=advance(rng); xrand=rng[WIDTH-1:0];
                rng=advance(rng); yrand=rng[WIDTH-1:0];
                // Exercise large quotients as well as large divisors.
                if (i[1]) yrand=bounds[rng[3:0]];
                offer(i[0],xrand,yrand);
                random_count=random_count+1;
            end
        end
        in_valid=0; retire(); repeat(3) tick();
        if (age!=-1 || accepted!=requested+4 || delivered!=requested || cancelled!=4 ||
            !stalls || signed_count*2!=delivered || !zeros || !overflow_count ||
            (WIDTH<=8 && (delivered!=(2<<(2*WIDTH)) || zeros!=(2<<WIDTH) || overflow_count!=1)) ||
            (WIDTH>8 && delivered!=2560))
            $fatal(1,"DIV_ORACLE_COVERAGE requested=%0d accepted=%0d delivered=%0d cancelled=%0d signed=%0d zeros=%0d overflow=%0d",
                   requested,accepted,delivered,cancelled,signed_count,zeros,overflow_count);
        $display("DIV_ORACLE_STATS directed=%0d random=%0d seed=%h cycles=%0d cancelled=%0d stalls=%0d signed=%0d zero=%0d overflow=%0d",
                 directed,random_count,SEED,cycles,cancelled,stalls,signed_count,zeros,overflow_count);
        $display("DIV_ORACLE_PASS width=%0d vectors=%0d",WIDTH,delivered);
        $finish;
    end
endmodule
