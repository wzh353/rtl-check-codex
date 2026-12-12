`timescale 1ns/1ps
module phase_tb #(parameter integer WIDTH=8);
    localparam integer MINIMUM=-(1 << (WIDTH-1)), MAXIMUM=-MINIMUM-1;
    localparam integer COMPLETE=0, CANCEL_BUSY=1, CANCEL_VALID=2;
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg signed [WIDTH-1:0] x_in=0, y_in=0;
    wire in_ready, out_valid, defined_out;
    wire signed [11:0] phase;
    phase_vector #(.WIDTH(WIDTH)) dut(.*);
    always #5 clk=!clk;

    // A negative count means idle. Zero presents the result before this edge.
    integer remaining=-1, accepted=0, delivered=0, blocked=0, cancelled=0, edges=0;
    integer pending_holds=0, distance;
    reg expected_ready, expected_valid, expected_defined, exact_phase;
    reg signed [11:0] expected_phase;
    reg holding=0;
    reg [12:0] held;
    string scene, vector_name;
    event driven, checked;

    task automatic reference(input integer x,y);
        real ideal;
        begin
            expected_defined=(x!=0 || y!=0);
            exact_phase=(x==0 || y==0 || x==y || x==-y);
            if (!expected_defined) expected_phase=0;
            else begin
                ideal=$atan2($itor(y),$itor(x)) * (2048.0/3.141592653589793);
                // Assignment to 12 bits wraps the rounded value at +pi.
                expected_phase=$rtoi($floor(ideal+0.5));
            end
        end
    endtask

    task automatic step(input bit reset_now, offer, take, input integer x,y);
        @(negedge clk);
        {rst,in_valid,out_ready}={reset_now,offer,take};
        x_in=x; y_in=y;
        expected_ready=!rst && remaining<0;
        expected_valid=(remaining==0);
        if (rst) scene="Reset";
        else if (expected_valid && take) scene={"Send ",vector_name};
        else if (expected_valid) scene={"Hold ",vector_name};
        else if (expected_ready && offer) scene={"Accept ",vector_name};
        else if (expected_ready) scene="Idle";
        else scene="Vectoring";
        ->driven;

        @(posedge clk);
        ->checked;
        if ({in_ready,out_valid} !== {expected_ready,expected_valid})
            $fatal(1,"Control at edge %0d expected ready/valid=%b%b got %b%b",edges,expected_ready,expected_valid,in_ready,out_valid);
        if (holding && {defined_out,phase} !== held)
            $fatal(1,"Result changed under backpressure at edge %0d",edges);
        if (expected_valid) begin
            if (defined_out !== expected_defined || (^phase) === 1'bx)
                $fatal(1,"Undefined or unknown result for %s",vector_name);
            distance=$signed(phase)-$signed(expected_phase);
            if (distance<0) distance=-distance;
            if (distance>2048) distance=4096-distance;
            if (distance > (exact_phase ? 0 : 1))
                $fatal(1,"%s expected=%0d got=%0d distance=%0d",vector_name,expected_phase,phase,distance);
        end

        // Read pre-edge values, then advance the independent reference.
        holding=!rst && expected_valid && !out_ready;
        if (holding) held={defined_out,phase};
        #1;
        edges=edges+1;
        if (rst) begin
            if (remaining>=0) cancelled=cancelled+1;
            remaining=-1;
        end else if (expected_valid) begin
            if (take) begin remaining=-1; delivered=delivered+1; end
            else blocked=blocked+1;
        end else if (remaining>0) remaining=remaining-1;
        else if (offer) begin
            reference($signed(x_in),$signed(y_in));
            accepted=accepted+1;
            remaining=16;
        end
    endtask

    task automatic present(input string label, input integer x,y,stalls,mode);
        // Offer the next vector through every stall and the previous transfer.
        if (remaining==0) begin
            repeat (pending_holds) step(0,1,0,x,y);
            step(0,1,1,x,y);
        end
        vector_name=label;
        step(0,1,1,x,y);
        repeat (mode==CANCEL_BUSY ? 4 : 16) step(0,0,1,0,0);
        if (mode!=COMPLETE) begin
            repeat (stalls) step(0,0,0,0,0);
            step(1,0,1,0,0);
        end else pending_holds=stalls;
    endtask

    initial begin
        step(1,0,1,0,0);
        present("near pi", WIDTH==12 ? -1304 : -114,1,2,COMPLETE);
        present("neighbor",WIDTH==12 ? -1303 : -113,1,0,COMPLETE);
        present("rounding",79,-2,1,COMPLETE);
        present("minimum diagonal",MINIMUM,MINIMUM,0,COMPLETE);
        present("interrupted",31,-15,0,CANCEL_BUSY);
        present("negative y",0,MINIMUM,0,COMPLETE);
        present("negative x",MINIMUM,0,0,COMPLETE);
        present("cancel pending",-1,1,1,CANCEL_VALID);
        present("origin",0,0,0,COMPLETE);
        present("positive x",MAXIMUM,0,0,COMPLETE);
        present("positive y",0,MAXIMUM,0,COMPLETE);
        present("fourth quadrant",31,-31,0,COMPLETE);
        step(0,0,1,0,0);
        step(0,0,1,0,0);
        $display("PHASE_TRACE width=%0d edges=%0d accepted=%0d delivered=%0d blocked=%0d cancelled=%0d",WIDTH,edges,accepted,delivered,blocked,cancelled);
        if (accepted!=12 || delivered!=10 || cancelled!=2 || blocked!=4 || remaining!=-1 || edges!=210)
            $fatal(1,"Incomplete phase coverage");
        $display("PHASE_PASS");
        $finish;
    end
endmodule
