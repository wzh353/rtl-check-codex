`timescale 1ns/1ps
module gray_public_tb;
    reg wclk=0, rclk=0, rst_n=1, advance=0;
    wire [2:0] launched, observed;
    gray_ptr dut(.*);
    task automatic src(input bit step); advance=step; #1; wclk=1; #1; wclk=0; endtask
    task automatic dst; #1; rclk=1; #1; rclk=0; endtask
    initial begin
        #1; rst_n=0; #1; rst_n=1;
        if(launched!==0 || observed!==0) $fatal(1,"reset");
        src(1); src(0); dst();
        if(launched!==1 || observed!==0) $fatal(1,"first destination sample");
        dst(); if(observed!==1) $fatal(1,"second destination sample");
        $display("PUBLIC_RESET_FIRST_ADVANCE_HOLD"); $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
