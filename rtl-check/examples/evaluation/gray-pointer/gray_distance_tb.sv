`timescale 1ns/1ps
module gray_distance_tb;
    reg wclk=0, rclk=0, rst_n=1, advance=0;
    wire [2:0] launched, observed;
    gray_ptr dut(.*);
    integer pos=0, edges=0, i;
    reg [2:0] last, delta;
    task automatic clock_source(input bit step);
        last=launched; advance=step; #1; wclk=1; #1;
        if(step) pos=(pos+1)%8;
        delta=last^launched;
        if((step && !(delta===3'b001 || delta===3'b010 || delta===3'b100)) || (!step && delta!==3'b000))
            $fatal(1,"distance pos=%0d step=%b last=%03b actual=%03b delta=%03b",pos,step,last,launched,delta);
        edges=edges+1; wclk=0;
    endtask
    initial begin
        #1; rst_n=0; #1; rst_n=1;
        for(i=0;i<8;i=i+1) begin clock_source(1); clock_source(0); end
        if(edges!=16 || pos!=0) $fatal(1,"incomplete source cycle");
        $display("DISTANCE_ONLY 8 ADVANCES 8 HOLDS 1 WRAP"); $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
