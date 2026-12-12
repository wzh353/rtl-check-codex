`timescale 1ns/1ps
// Standalone, black-box atan2 and handshake oracle. No DUT internal references.
module angle_oracle_tb #(parameter integer WIDTH=8);
    localparam integer LO=-(1 << (WIDTH-1)), HI=(1 << (WIDTH-1))-1;
    localparam real PI=3.1415926535897932384626433832795;
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg signed [WIDTH-1:0] x_in=0, y_in=0;
    wire in_ready, out_valid, defined_out;
    wire signed [11:0] phase;
    phase_vector #(.WIDTH(WIDTH)) dut(.*);

    integer age=-1, sx, sy, held_phase, cycles=0;
    integer accepted=0, cancelled=0, delivered=0, stalls=0, presented=0;
    integer peak=0, off_by_one=0, axes=0, diagonals=0, zeros=0;
    integer seam=0, wrapped=0, requested=0;
    reg held_defined;
    function automatic integer abs_i(input integer value);
        abs_i=(value<0) ? -value : value;
    endfunction
    function automatic integer distance(input integer a, input integer b);
        integer linear;
        begin
            linear=abs_i(a-b);
            distance=(linear>2048) ? 4096-linear : linear;
        end
    endfunction
    function automatic integer ideal(input integer x, input integer y);
        real code;
        integer nearest;
        begin
            if (x==0 && y==0) ideal=0;
            else if (y==0 && x<0) ideal=-2048;
            else begin
                code=$atan2($itor(y),$itor(x))*(2048.0/PI);
                nearest=$rtoi(code+((code<0.0) ? -0.5 : 0.5));
                ideal=(nearest>=2048) ? nearest-4096 : nearest;
            end
        end
    endfunction

    task automatic check_result;
        integer target, error, limit;
        begin
            if ((^phase)===1'bx || defined_out !== (sx!=0 || sy!=0))
                $fatal(1,"ORACLE_PAYLOAD x=%0d y=%0d defined=%b phase=%b",sx,sy,defined_out,phase);
            held_phase=$signed(phase);
            held_defined=defined_out;
            target=ideal(sx,sy);
            error=distance(held_phase,target);
            limit=(sx==0 || sy==0 || abs_i(sx)==abs_i(sy)) ? 0 : 1;
            if (error>limit) begin
                if (abs_i(held_phase-target)>2048)
                    $fatal(1,"ORACLE_WRAP x=%0d y=%0d expected=%0d got=%0d circular_error=%0d limit=%0d",sx,sy,target,held_phase,error,limit);
                $fatal(1,"ORACLE_PHASE x=%0d y=%0d expected=%0d got=%0d circular_error=%0d limit=%0d",sx,sy,target,held_phase,error,limit);
            end
            presented=presented+1;
            if (sx==0 && sy==0) zeros=zeros+1;
            else if (sx==0 || sy==0) axes=axes+1;
            else if (abs_i(sx)==abs_i(sy)) diagonals=diagonals+1;
            if (sx<0 && sy!=0 && abs_i(target)>=2047) seam=seam+1;
            if (abs_i(held_phase-target)>2048) wrapped=wrapped+1;
            if (error==1) off_by_one=off_by_one+1;
            if (error>peak) peak=error;
        end
    endtask

    // -1 idle, 0 accepted, 1..15 working, 16 pending. All stimulus is
    // settled before the edge. Check before and 1 ns after every edge.
    task automatic tick;
        reg first_complete;
        begin
            first_complete=!rst && age==15;
            #1;
            if (in_ready !== (!rst && age<0))
                $fatal(1,"ORACLE_READY_PRE cycle=%0d age=%0d rst=%b ready=%b",cycles,age,rst,in_ready);
            if (!rst && out_valid !== (age==16))
                $fatal(1,"ORACLE_VALID_PRE cycle=%0d age=%0d valid=%b",cycles,age,out_valid);
            if (!rst && age==16 && ({defined_out,phase} !== {held_defined,held_phase[11:0]}))
                $fatal(1,"ORACLE_UNSTABLE_PRE cycle=%0d x=%0d y=%0d",cycles,sx,sy);
            clk=1;
            cycles=cycles+1;
            if (rst) begin
                if (age>=0) cancelled=cancelled+1;
                age=-1;
            end else if (age<0) begin
                if (in_valid) begin
                    sx=$signed(x_in); sy=$signed(y_in);
                    accepted=accepted+1;
                    age=0;
                end
            end else if (age==16) begin
                if (out_ready) begin
                    delivered=delivered+1;
                    age=-1;
                end else stalls=stalls+1;
            end else age=age+1;
            #1;
            if (in_ready !== (!rst && age<0) || out_valid !== (age==16))
                $fatal(1,"ORACLE_LATENCY cycle=%0d age=%0d rst=%b ready=%b valid=%b x=%0d y=%0d",cycles,age,rst,in_ready,out_valid,sx,sy);
            if (age==16) begin
                if (first_complete) check_result();
                else if ({defined_out,phase} !== {held_defined,held_phase[11:0]})
                    $fatal(1,"ORACLE_UNSTABLE_POST cycle=%0d x=%0d y=%0d",cycles,sx,sy);
            end
            #1; clk=0;
        end
    endtask

    task automatic abort_at(input integer delay_edges, input bit ready);
        begin
            in_valid=1; x_in=LO; y_in=HI; out_ready=0; tick();
            in_valid=0; x_in=0; y_in=0;
            repeat(delay_edges) tick();
            rst=1; in_valid=1; out_ready=ready; tick();
            rst=0; in_valid=0; out_ready=1;
            repeat(18) tick();
        end
    endtask
    task automatic drain;
        integer wait_cycles;
        begin
            if (age==0) begin
                wait_cycles=(requested%16==1) ? 4 : 0;
                out_ready=(wait_cycles==0);
                repeat(16) tick();
                repeat(wait_cycles) tick();
                out_ready=1; tick();
            end
        end
    endtask
    task automatic push(input integer x, input integer y);
        begin
            if (x<LO || x>HI || y<LO || y>HI) $fatal(1,"Out-of-range stimulus");
            // Offer the next vector under backpressure. It must wait through
            // the previous output handshake and be accepted one edge later.
            in_valid=1; x_in=x; y_in=y;
            drain();
            requested=requested+1;
            tick();
        end
    endtask

    function automatic [31:0] advance(input reg [31:0] state);
        reg [31:0] v;
        begin
            v=state^(state<<13); v=v^(v>>17); advance=v^(v<<5);
        end
    endfunction
    integer i,j,a,b, directed=0, random_count=0;
    reg [31:0] rng=32'h136a_2b9d;
    initial begin
        if (WIDTH<4 || WIDTH>12) $fatal(1,"WIDTH must be 4..12");
        if (distance(2047,-2048)!=1 || distance(-2048,2047)!=1 ||
            distance(2046,-2048)!=2 || distance(-2047,2047)!=2 ||
            distance(0,-2048)!=2048 || ideal(-2048,1)!=-2048 ||
            ideal(-1303,1)!=2047 || ideal(-1304,1)!=-2048)
            $fatal(1,"ORACLE_WRAP_SELFTEST");
        in_valid=1; repeat(2) tick(); rst=0;
        abort_at(0,1); abort_at(8,0); abort_at(15,1);
        abort_at(16,1); abort_at(19,0);
        if (WIDTH<=8) begin
            for (i=LO;i<=HI;i=i+1)
                for (j=LO;j<=HI;j=j+1) push(i,j);
            directed=requested;
        end else begin
            // Every representable point on the axes, both diagonals, the
            // most-negative row and column, and both sides of the pi seam.
            for (i=LO;i<=HI;i=i+1) begin
                push(i,0); push(0,i); push(i,i);
                if (i!=LO) push(i,-i);
                push(LO,i); push(i,LO);
                if (i<0) begin
                    push(i,1); push(i,-1); push(i,2); push(i,-2);
                end
            end
            push(HI,LO+1); push(LO+1,HI); push(HI,HI-1); push(HI-1,HI);
            directed=requested;
            for (i=0;i<8192;i=i+1) begin
                rng=advance(rng); a=$signed(rng[WIDTH-1:0]);
                rng=advance(rng); b=$signed(rng[WIDTH-1:0]);
                push(a,b);
                random_count=random_count+1;
            end
        end
        in_valid=0; drain(); repeat(3) tick();
        if (age!=-1 || accepted!=requested+5 || delivered!=requested || cancelled!=5 ||
            presented!=requested+2 || !stalls || !zeros || !diagonals || !axes ||
            (WIDTH<=8 && delivered!=(1<<(2*WIDTH))) || (WIDTH==12 && !seam))
            $fatal(1,"ORACLE_COVERAGE accepted=%0d cancelled=%0d delivered=%0d requested=%0d presented=%0d",accepted,cancelled,delivered,requested,presented);
        $display("ORACLE_STATS width=%0d directed=%0d random=%0d seed=136a2b9d cycles=%0d cancelled=%0d stalls=%0d presented=%0d zero=%0d axes=%0d diagonal=%0d seam=%0d wrapped=%0d off_by_one=%0d max_error=%0d",WIDTH,directed,random_count,cycles,cancelled,stalls,presented,zeros,axes,diagonals,seam,wrapped,off_by_one,peak);
        $display("ORACLE_PASS width=%0d vectors=%0d",WIDTH,delivered);
        $finish;
    end
endmodule
