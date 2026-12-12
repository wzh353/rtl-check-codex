`timescale 1ns/1ps
module div_tb #(parameter integer WIDTH=8);
    localparam [WIDTH-1:0] MINIMUM={1'b1,{(WIDTH-1){1'b0}}};
    localparam [WIDTH-1:0] MAXIMUM=~MINIMUM, ONES={WIDTH{1'b1}};
    localparam integer COMPLETE=0, CANCEL_BUSY=1, CANCEL_VALID=2;
    reg clk=0, rst=1, in_valid=0, signed_mode=0, out_ready=0;
    reg [WIDTH-1:0] dividend=0, divisor=0;
    wire in_ready, out_valid;
    wire [WIDTH-1:0] quotient, remainder;
    divrem #(.WIDTH(WIDTH)) dut(.*);
    always #5 clk=!clk;

    integer remaining=-1, accepted=0, delivered=0, blocked=0, cancelled=0, edges=0;
    integer pending_holds=0;
    reg expected_ready, expected_valid, holding=0;
    reg [WIDTH-1:0] expected_q, expected_r;
    reg [2*WIDTH-1:0] held;
    string scene, vector_name;
    event driven, checked;

    // Widen both operands before the signed operations. This also represents
    // unsigned values and the positive mathematical quotient of MIN / -1.
    task automatic reference;
        reg signed [WIDTH:0] a, b;
        begin
            a={signed_mode && dividend[WIDTH-1],dividend};
            b={signed_mode && divisor[WIDTH-1],divisor};
            if (b==0) begin
                expected_q=ONES;
                expected_r=dividend;
            end else begin
                expected_q=a/b;
                expected_r=a%b;
            end
        end
    endtask

    task automatic step(input bit reset_now,offer,take,mode,input [WIDTH-1:0] a,b);
        @(negedge clk);
        {rst,in_valid,out_ready,signed_mode}={reset_now,offer,take,mode};
        dividend=a; divisor=b;
        expected_ready=!rst && remaining<0;
        expected_valid=(remaining==0);
        if (rst) scene="Reset";
        else if (expected_valid && take) scene={"Send ",vector_name};
        else if (expected_valid) scene={"Hold ",vector_name};
        else if (expected_ready && offer) scene={"Accept ",vector_name};
        else if (expected_ready) scene="Idle";
        else scene="Dividing";
        ->driven;

        @(posedge clk);
        ->checked;
        if ({in_ready,out_valid} !== {expected_ready,expected_valid})
            $fatal(1,"Control at edge %0d expected ready/valid=%b%b got %b%b",edges,expected_ready,expected_valid,in_ready,out_valid);
        if (holding && {quotient,remainder} !== held)
            $fatal(1,"Changed stalled result at edge %0d",edges);
        if (expected_valid) begin
            if ({quotient,remainder} !== {expected_q,expected_r})
                $fatal(1,"%s expected q=%h r=%h got q=%h r=%h",vector_name,expected_q,expected_r,quotient,remainder);
        end
        holding=!rst && expected_valid && !out_ready;
        if (holding) held={quotient,remainder};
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
            reference();
            accepted=accepted+1;
            remaining=WIDTH;
        end
    endtask

    task automatic present(input string label,input bit mode,input [WIDTH-1:0] a,b,input integer stalls,action);
        integer i;
        // Hold the next request through the previous output transfer.
        if (remaining==0) begin
            repeat (pending_holds) step(0,1,0,mode,a,b);
            step(0,1,1,mode,a,b);
        end
        vector_name=label;
        step(0,1,1,mode,a,b);
        // Changing idle pins must not change the captured signs or magnitudes.
        for (i=0;i<(action==CANCEL_BUSY ? WIDTH/2 : WIDTH);i=i+1)
            step(0,0,1,!mode,~a+i,b+i+1);
        if (action!=COMPLETE) begin
            repeat (stalls) step(0,0,0,0,0,0);
            step(1,0,1,0,0,0);
        end else pending_holds=stalls;
    endtask

    initial begin
        step(1,0,1,0,0,0);
        present("negative dividend",1,-7,3,2,COMPLETE);
        present("same bits unsigned",0,-7,3,0,COMPLETE);
        present("negative divisor",1,7,-3,1,COMPLETE);
        present("two negatives",1,-7,-3,0,COMPLETE);
        present("signed overflow",1,MINIMUM,ONES,0,COMPLETE);
        present("interrupted",0,ONES,0,0,CANCEL_BUSY);
        present("negative over zero",1,-7,0,0,COMPLETE);
        present("unsigned over zero",0,ONES,0,0,COMPLETE);
        present("zero over zero",1,0,0,0,COMPLETE);
        present("large unsigned divisor",0,ONES,MINIMUM+2,0,COMPLETE);
        present("minimum divisor",1,MAXIMUM,MINIMUM,0,COMPLETE);
        present("cancel held result",1,9,3,1,CANCEL_VALID);
        present("minimum dividend",1,MINIMUM,2,0,COMPLETE);
        present("unsigned identity",0,ONES,1,0,COMPLETE);
        present("zero quotient",0,0,7,0,COMPLETE);
        present("positive maximum",1,MAXIMUM,3,0,COMPLETE);
        step(0,0,1,0,0,0);
        step(0,0,1,0,0,0);
        $display("DIV_TRACE width=%0d edges=%0d accepted=%0d delivered=%0d blocked=%0d cancelled=%0d",WIDTH,edges,accepted,delivered,blocked,cancelled);
        if (accepted!=16 || delivered!=14 || cancelled!=2 || blocked!=4 || remaining!=-1 || edges!=38+15*WIDTH+WIDTH/2)
            $fatal(1,"Incomplete division coverage");
        $display("DIV_PASS");
        $finish;
    end
endmodule
