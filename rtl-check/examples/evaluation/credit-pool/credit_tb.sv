`timescale 1ns/1ps
module credit_tb;
    reg clk=0, rst, take, give;
    wire take_ok, give_ok;
    wire [1:0] free_slots, used_slots;
    credit_pool dut(.*);
    task tick(input r,t,g);
        {rst,take,give} = {r,t,g};
        #5; clk=1; #1; clk=0; #4;
    endtask
    initial begin
        tick(1,0,0);
        if ({free_slots,used_slots} !== {2'd3,2'd0}) $fatal(1,"Reset balance");
        tick(0,1,0);
        if ({free_slots,used_slots} !== {2'd2,2'd1}) $fatal(1,"First grant");
        tick(0,0,1);
        if ({free_slots,used_slots} !== {2'd3,2'd0}) $fatal(1,"First return");
        $display("CREDIT_PASS");
        $finish;
    end
endmodule
