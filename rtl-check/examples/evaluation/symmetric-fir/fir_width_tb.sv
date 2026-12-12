`timescale 1ns/1ps
module fir_width_tb #(parameter integer WIDTH=5, ALTERNATE=0);
    localparam integer H=1<<(WIDTH-1);
    reg clk=0, rst=1, in_valid=0, out_ready=1;
    reg signed [WIDTH-1:0] in_sample=0, expected;
    wire in_ready,out_valid;
    wire signed [WIDTH-1:0] out_sample;
    symmetric_fir #(.WIDTH(WIDTH)) dut(.*);
    always #5 clk=~clk;

    event driven, checked;
    string scene;
    reg space, pending;
    integer accepted=0, delivered=0;
    task automatic step(input integer k, input integer x, input integer y, input string label_text);
        // Hold reset over the first sampling edge. Drive the other rows at falling edges.
        if (k<0) #1; else @(negedge clk);
        scene=label_text;
        rst=(k<0);
        in_valid=(k>=0 && k<4);
        in_sample=x;
        space=!rst;
        pending=(k>=2 && k<6);
        expected=y;
        if (x< -H || x>=H || y< -H || y>=H) $fatal(1,"Bad width fixture");
        ->driven;
        @(posedge clk);
        ->checked;
        if (in_ready !== space || (!rst && out_valid !== pending))
            $fatal(1,"Width control W=%0d k=%0d ready=%b valid=%b",WIDTH,k,in_ready,out_valid);
        if (pending && out_sample !== expected)
            $fatal(1,"Width probe W=%0d alt=%0d item=%0d expected=%0d actual=%0d",WIDTH,ALTERNATE,k-1,expected,out_sample);
        if (in_valid && in_ready) accepted=accepted+1;
        if (!rst && out_valid && out_ready) delivered=delivered+1;
    endtask

    // With H divisible by 16 these answers are exact, except the deliberate
    // negative saturation on item 4 of the all-minimum sequence.
    initial begin
        if (WIDTH<5 || WIDTH>12 || (ALTERNATE!=0 && ALTERNATE!=1)) $fatal(1,"Bad probe settings");
        step(-1,0,0,"reset");
        step(0,-H,0,"minimum");
        step(1,ALTERNATE ? 0 : -H,0,"second input");
        step(2,-H,H/16,"first result");
        step(3,ALTERNATE ? 0 : -H,ALTERNATE ? -4*H/16 : -3*H/16,"accept last input");
        step(4,0,ALTERNATE ? -9*H/16 : -13*H/16,"drain first");
        step(5,0,ALTERNATE ? -H/2 : -H,ALTERNATE ? "paired minima" : "negative saturation");
        step(6,0,0,"drain complete");
        #1;
        if (accepted!=4 || delivered!=4) $fatal(1,"Missing FIR transfers");
        $display("WIDTH_PASS width=%0d alt=%0d accepted=%0d delivered=%0d",WIDTH,ALTERNATE,accepted,delivered);
        $finish;
    end
endmodule
