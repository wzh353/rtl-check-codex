`timescale 1ns/1ps
module hamming_matrix_tb;
    reg clk=0, rst_n=0, in_valid=0;
    reg [7:0] codeword=0;
    wire out_valid, corrected, uncorrectable;
    wire [3:0] data;
    hamming84_rx dut(.*);
    always #5 clk=~clk;

    // Linear encoder from four basis codewords, independent of the receiver's syndrome logic.
    function automatic [7:0] encode(input [3:0] nibble);
        encode=(nibble[0]?8'hd2:0)^(nibble[1]?8'h55:0)^
               (nibble[2]?8'h99:0)^(nibble[3]?8'he1:0);
    endfunction
    integer seed,i,a,b,clean_count=0,single_count=0,double_count=0;
    reg [255:0] received=0;
    reg [3:0] last_data,nibble;
    task automatic receive(input [3:0] sent,input [7:0] mask,input integer flips);
        @(negedge clk);
        rst_n=1; in_valid=1; codeword=encode(sent)^mask;
        received[codeword]=1;
        last_data=flips==2 ? 4'h0 : sent;
        @(posedge clk); #1;
        if ({out_valid,corrected,uncorrectable}!=={1'b1,flips==1,flips==2} || data!==last_data)
            $fatal(1,"sent=%h mask=%h received=%h flips=%0d data=%h flags=%b%b%b",sent,mask,codeword,flips,data,out_valid,corrected,uncorrectable);
        if (flips==0) clean_count++;
        else if (flips==1) single_count++;
        else double_count++;
    endtask
    task automatic bubble(input bit reset_n);
        @(negedge clk); rst_n=reset_n; in_valid=!reset_n; codeword=8'bx1z01011;
        @(posedge clk); #1;
        if ({out_valid,corrected,uncorrectable}!==0 || data!==last_data) $fatal(1,"idle/reset hold");
    endtask
    initial begin
        if (!$value$plusargs("HAM_SEED=%d",seed)) seed=11;
        for (i=0;i<16;i=i+1) begin
            nibble=i*5+seed;
            receive(nibble,0,0);
            for (a=0;a<8;a=a+1) begin
                receive(nibble,8'h1<<a,1);
                for (b=a+1;b<8;b=b+1) receive(nibble,(8'h1<<a)|(8'h1<<b),2);
            end
            receive(nibble,0,0);
            bubble(1); bubble(0);
        end
        if (clean_count!=32 || single_count!=128 || double_count!=448 || !(&received)) $fatal(1,"incomplete campaign");
        $display("HAMMING seed=%0d unique_words=256 clean=32 single=128 double=448 bubbles=32",seed);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
