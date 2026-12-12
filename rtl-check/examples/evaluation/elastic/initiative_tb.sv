`timescale 1ns/1ps
module initiative_tb;
    reg clk=0, rst_n=0, in_valid=0, in_last=0, out_ready=0;
    reg [7:0] in_data=0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    elastic_stage dut(.*);
    always #5 clk = ~clk;

    integer cycle, sent=0, received=0, first_valid=-1, first_ready=-1;
    bit fixed_delay, reactive, closed, expect_offer=0;
    initial begin
        fixed_delay=$test$plusargs("FIXED_DELAY");
        reactive=$test$plusargs("WAIT_FOR_VALID");
        closed=$test$plusargs("KEEP_CLOSED");
        if (int'(fixed_delay)+int'(reactive)+int'(closed)>1) $fatal(1,"choose one receiver");
        for (cycle=0; cycle<10; cycle=cycle+1) begin
            @(negedge clk);
            rst_n=1;
            in_valid=(sent==0);
            {in_last,in_data}=in_valid ? 9'h1a6 : 9'h05b;
            if (closed) out_ready=0;
            else if (reactive) out_ready=(first_valid>=0 && cycle>=first_valid+2);
            else if (fixed_delay) out_ready=(cycle>=4);
            else out_ready=1;
            @(posedge clk);
            if (out_ready && first_ready<0) first_ready=cycle;
            if (out_valid && first_valid<0) first_valid=cycle;
            if ((reactive || closed) && expect_offer) begin
                if (out_valid !== 1'b1 && first_valid<0)
                    $fatal(1,"accepted input lacks next-cycle offer cycle=%0d ready=%b valid=%b",cycle,out_ready,out_valid);
                if ({out_valid,out_last,out_data} !== 10'h3a6)
                    $fatal(1,"pending offer changed cycle=%0d ready=%b valid=%b",cycle,out_ready,out_valid);
            end
            if (out_valid && out_ready) begin
                if (received>=sent || {out_last,out_data} !== 9'h1a6) $fatal(1,"unexpected transfer cycle=%0d",cycle);
                received=received+1;
                expect_offer=0;
            end
            if (in_valid && in_ready) begin sent=sent+1; expect_offer=1; end
        end
        if (sent!=1 || received!=(closed?0:1))
            $fatal(1,"receiver check sent=%0d received=%0d first_valid=%0d first_ready=%0d",sent,received,first_valid,first_ready);
        $display("INITIATIVE sent=%0d received=%0d first_valid=%0d first_ready=%0d",sent,received,first_valid,first_ready);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
