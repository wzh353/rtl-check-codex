`timescale 1ns/1ps
module audio_tb #(parameter integer MODE=0);
    localparam WIDTH=8, RESULT_BITS=12, INPUTS=48;
    reg clk=0,rst=1,in_valid=0,out_ready=0;
    reg signed [WIDTH-1:0] in_sample=0;
    wire in_ready,out_valid;
    wire signed [RESULT_BITS-1:0] out_sample;
    cic_stream dut(.*);
    integer seed,cycle=0,sent=0,delivered=0,bubbles=0,blocked=0;
    integer history[0:3], sum, j;
    reg [31:0] state;
    reg initialized=0, keep_offer=0, pending=0, expected_ready, check_value;
    reg signed [RESULT_BITS-1:0] pending_sample=0;
    string scene;
    event driven, checked;

    function automatic signed [7:0] audio(input integer n);
        if (MODE==0) audio=0;
        else if (n==0) audio=113;
        else if (MODE==1) audio=0;
        else if (n<12) audio=-128;
        else if (n<23) audio=127;
        else audio=(n*57+11);
    endfunction

    task automatic step(input reg reset_now, offer, ready_now, input reg signed [7:0] sample_now);
        #3; {rst,in_valid,out_ready,in_sample}={reset_now,offer,ready_now,sample_now};
        scene=reset_now ? "Reset" : !offer ? "Input bubble" : !ready_now ? "Sink stalled" : "Stream";
        ->driven;
        #2; clk=1;
        expected_ready=!pending || out_ready;
        check_value=pending && (MODE==4 || out_ready);
        if (initialized) begin
            ->checked;
            if (out_valid !== pending || in_ready !== expected_ready)
                $fatal(1,"CIC control accepted=%0d expected=%b/%b actual=%b/%b",sent,expected_ready,pending,in_ready,out_valid);
            if (check_value && out_sample !== pending_sample)
                $fatal(1,"CIC sample accepted=%0d retired=%0d ready=%b expected=%0d actual=%0d",sent,delivered,out_ready,$signed(pending_sample),$signed(out_sample));
        end
        // Allow the observer and DUT to read the original check before advancing the reference.
        #1;
        if (rst) begin
            pending=0; pending_sample=0; keep_offer=0;
            for (j=0;j<4;j=j+1) history[j]=0;
        end else begin
            if (!offer) bubbles=bubbles+1;
            if (pending && !out_ready) blocked=blocked+1;
            keep_offer=offer && !expected_ready;
            if (pending && out_ready) begin pending=0; delivered=delivered+1; end
            if (offer && expected_ready) begin
                // Explicit FIR at the accepted input index for N=2, R=3, M=1.
                sum=$signed(in_sample)+2*history[0]+3*history[1]+2*history[2]+history[3];
                for (j=3;j>0;j=j-1) history[j]=history[j-1];
                history[0]=$signed(in_sample);
                if (sent%3==2) begin pending=1; pending_sample=sum; end
                sent=sent+1;
            end
        end
        initialized=1;cycle=cycle+1; #4;clk=0;
    endtask

    reg offer,ready_now;
    initial begin
        if (!$value$plusargs("CIC_SEED=%d",seed)) seed=37;
        state=seed;step(1,0,1,0);
        while (sent<INPUTS || pending) begin
            state=state*32'd1664525+32'd1013904223;
            offer=(sent<INPUTS) && (keep_offer || MODE<3 || (state[30:28]!=0 && cycle%11!=5));
            ready_now=(MODE<3) || !(cycle%13>=8 || state[25:23]==1);
            step(0,offer,ready_now,offer ? audio(sent) : -8'sd93);
            if (cycle>400) $fatal(1,"No progress");
        end
        if (delivered!=16 || (MODE>=3 && (bubbles<3 || blocked<3))) $fatal(1,"CIC public coverage incomplete");
        $display("CIC_AUDIO mode=%0d seed=%0d accepted=%0d retired=%0d bubbles=%0d blocked=%0d",MODE,seed,sent,delivered,bubbles,blocked);
        $display("AUDIO_PASS");$finish;
    end
endmodule
