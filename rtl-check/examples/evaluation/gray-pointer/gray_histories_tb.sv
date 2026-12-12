`timescale 1ns/1ps
module gray_histories_tb;
    reg wclk=0, rclk=0, rst_n=1, advance=0;
    wire [2:0] launched, observed;
    gray_ptr dut(.*);
    integer pos, captured, state_id, skips, k, histories=0, holds=0, wraps=0, source_checks=0, dest_checks=0;
    function automatic [2:0] gray(input integer n);
        case(n)
            0:gray=3'b000; 1:gray=3'b001; 2:gray=3'b011; 3:gray=3'b010;
            4:gray=3'b110; 5:gray=3'b111; 6:gray=3'b101; 7:gray=3'b100;
            default: gray=3'bxxx;
        endcase
    endfunction
    function automatic integer changes(input [2:0] a,input [2:0] b);
        reg [2:0] delta;
        begin delta=a^b; changes={2'b0,delta[0]}+{2'b0,delta[1]}+{2'b0,delta[2]}; end
    endfunction
    task automatic reset;
        rst_n=1; #1; rst_n=0; #1;
        if(launched!==0 || observed!==0) $fatal(1,"reset gray state");
        pos=0; captured=0; rst_n=1;
    endtask
    task automatic src(input bit step);
        reg [2:0] prior;
        prior=launched; advance=step; #1; wclk=1; #1;
        if(step) begin if(pos==7) wraps=wraps+1; pos=(pos+1)%8; end
        else holds=holds+1;
        if(changes(launched,prior) !== (step ? 1 : 0))
            $fatal(1,"source transition pos=%0d step=%b prior=%b actual=%b distance=%0d",pos,step,prior,launched,changes(launched,prior));
        if(launched!==gray(pos)) $fatal(1,"source code pos=%0d expected=%b actual=%b",pos,gray(pos),launched);
        source_checks=source_checks+1; wclk=0;
    endtask
    task automatic dst;
        #1; rclk=1; #1;
        if(observed!==gray(captured)) $fatal(1,"destination sample pointer=%0d expected=%b got=%b",captured,gray(captured),observed);
        captured=pos; dest_checks=dest_checks+1; rclk=0;
    endtask
    task automatic simultaneous(input bit step);
        integer source_before_edge;
        source_before_edge=pos;
        advance=step;
        #1; {wclk,rclk}=2'b11; #1;
        pos=(pos+step)%8;
        if(launched!==gray(pos) || observed!==gray(captured))
            $fatal(1,"coincident source=%0d captured=%0d launched=%b observed=%b",pos,captured,launched,observed);
        captured=source_before_edge;
        {wclk,rclk}=2'b00;
    endtask
    reg [2:0] before_skip;
    initial begin
        reset(); src(1); src(1); dst(); before_skip=observed; dst();
        if(before_skip!==3'b000 || observed!==3'b011 || changes(before_skip,observed)!==2) $fatal(1,"skip experiment");
        $display("DEST_ALLOWED_SKIP %03b TO %03b DISTANCE %0d",before_skip,observed,changes(before_skip,observed));
        for(state_id=0;state_id<8;state_id=state_id+1) for(skips=0;skips<8;skips=skips+1) begin
            reset();
            repeat(state_id) src(1);
            dst(); dst(); src(0);
            for(k=0;k<skips;k=k+1) src(1);
            dst(); src(0); dst();
            histories=histories+1;
        end
        if(histories!=64 || holds!=128 || wraps!=28 || source_checks!=578 || dest_checks!=258)
            $fatal(1,"coverage %0d %0d %0d %0d %0d",histories,holds,wraps,source_checks,dest_checks);
        $display("GRAY_HISTORIES %0d HOLDS %0d WRAPS %0d SOURCE_CHECKS %0d DST_CHECKS %0d",histories,holds,wraps,source_checks,dest_checks);
        for(state_id=0;state_id<8;state_id=state_id+1) begin
            reset();
            repeat(state_id) src(1);
            simultaneous(0); dst(); dst();
            simultaneous(1); dst(); dst();
        end
        $display("COINCIDENT_EDGES 16 ADVANCES 8 HOLDS 8");
        $display("GRAY_VALIDATED"); $finish;
    end
endmodule
