`timescale 1ns/1ps
module fir_tb #(parameter integer MODE=0);
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg signed [7:0] in_sample=0;
    wire in_ready, out_valid;
    wire signed [7:0] out_sample;
    symmetric_fir dut(.*);
    always #5 clk=!clk;

    integer d1=0,d2=0,d3=0,d4=0;
    integer accepted=0, delivered=0, flushed=0, edges=0;
    reg waiting=0, pending=0, space;
    reg signed [7:0] next_result=0, expected=0;
    string scene;
    event driven,checked;

    function automatic signed [7:0] quantize(input integer numerator);
        integer q,r;
        begin
            q=numerator/16;
            r=numerator%16;
            if (r>8 || (r==8 && q[0])) q=q+1;
            if (r< -8 || (r== -8 && q[0])) q=q-1;
            quantize=(q>127) ? 127 : (q< -128) ? -128 : q;
        end
    endfunction

    task automatic step(input string label, input bit reset_now, offer, take, input integer data);
        @(negedge clk);
        scene=label;
        {rst,in_valid,out_ready,in_sample}={reset_now,offer,take,data[7:0]};
        space=!reset_now && (!waiting || !pending || take);
        ->driven;
        @(posedge clk);
        ->checked;
        if ({in_ready,out_valid} !== {space,pending})
            $fatal(1,"FIR control %s expected=%b%b actual=%b%b",scene,space,pending,in_ready,out_valid);
        if (pending && out_sample !== expected)
            $fatal(1,"FIR output %s expected=%0d actual=%0d",scene,expected,out_sample);
        #1;
        edges=edges+1;
        if (reset_now) begin
            flushed=flushed+waiting+pending;
            waiting=0; pending=0;
            d1=0; d2=0; d3=0; d4=0;
        end else begin
            if (pending && take) begin delivered=delivered+1; pending=0; end
            if (!pending && waiting) begin expected=next_result; pending=1; waiting=0; end
            if (offer && space) begin
                next_result=quantize(-data+4*d1+10*d2+4*d3-d4);
                waiting=1; accepted=accepted+1;
                d4=d3; d3=d2; d2=d1; d1=data;
            end
        end
    endtask

    task automatic sample(input integer data);
        step("stream",0,1,1,data);
    endtask

    task automatic isolated(input integer data);
        sample(data);
        repeat (4) sample(0);
    endtask

    initial begin
        step("reset",1,0,0,0);
        case (MODE)
            0: repeat (6) sample(0);
            1: isolated(64);
            2: begin
                sample(-128); repeat(3) sample(127); sample(-128);
                sample(127); repeat(3) sample(-128); sample(127);
                repeat(4) sample(0);
            end
            3: begin
                isolated(8); isolated(-24); isolated(24); isolated(-40); isolated(40);
            end
            4: begin
                step("impulse",0,1,1,64);
                step("second sample",0,1,1,0);
                step("hold first output",0,1,0,-32);
                step("hold both slots",0,1,0,-32);
                step("consume and replace",0,1,1,-32);
                step("input bubble",0,0,1,93);
                step("fill empty first slot",0,1,0,16);
                step("resume",0,1,1,0);
                step("flush both slots",1,0,0,0);
                step("post-reset tie",0,1,1,8);
                step("gap after restart",0,0,1,-99);
                step("negative half to zero",0,1,1,0);
                step("keep history",0,1,1,0);
            end
            default: $fatal(1,"Bad mode");
        endcase
        repeat (3) step("drain",0,0,1,0);
        if (waiting || pending || accepted!=delivered+flushed) $fatal(1,"Incomplete drain");
        $display("FIR_PASS mode=%0d edges=%0d accepted=%0d delivered=%0d flushed=%0d",MODE,edges,accepted,delivered,flushed);
        $finish;
    end
endmodule
