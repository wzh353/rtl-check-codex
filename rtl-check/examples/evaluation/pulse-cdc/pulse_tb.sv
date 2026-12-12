`timescale 1ns/1ps
module pulse_tb;
    reg src_clk=0,dst_clk=0,rst_n=1,src_pulse=0;
    wire dst_pulse;
    pulse_sync dut(.*);
    always #5 src_clk=~src_clk;
    initial begin #1; forever #7 dst_clk=~dst_clk; end
    integer issued=0, seen=0, first_sample=0, previous_sample=0, ordinal=0;
    reg expected;
    always @(posedge src_clk) if (rst_n && src_pulse) issued=issued+1;
    always @(posedge dst_clk) begin
        ordinal=ordinal+1;
        expected=(first_sample!=previous_sample);
        previous_sample=first_sample;
        first_sample=issued;
        #1;
        if (dst_pulse !== expected)
            $fatal(1,"destination edge=%0d issued=%0d expected=%b actual=%b",ordinal,issued,expected,dst_pulse);
        if(dst_pulse) seen=seen+1;
    end
    initial begin
        #2; rst_n=0; #10; rst_n=1;
        repeat(4) begin
            @(negedge src_clk); src_pulse=1;
            @(negedge src_clk); src_pulse=0;
            repeat(4) @(negedge dst_clk);
        end
        if(issued!=4 || seen!=4) $fatal(1,"delivered %0d / %0d",seen,issued);
        $display("PUBLIC_PULSES 4 DELIVERED 4");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
