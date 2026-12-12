`timescale 1ns/1ps
module reset_release_tb;
    reg clk=0, arst_n=1, expected;
    wire released;
    string scene;
    event drove, checked;
    reset_release dut (.*);
    task automatic drive_reset(input bit level);
        arst_n = level;
        -> drove;
        #0;
    endtask
    task automatic verify(input bit wanted,input string label_text);
        expected=wanted; scene=label_text;
        -> checked;
        if (released !== expected)
            $fatal(1,"%s expected=%b actual=%b",scene,expected,released);
        #0;
    endtask
    task automatic clock_check(input bit wanted,input string label_text);
        #2; clk=1; #1; verify(wanted,label_text); #1; clk=0;
    endtask
    initial begin
        #3; drive_reset(0); #1; verify(0,"Asynchronous assertion");
        #1; drive_reset(1); clock_check(0,"First release edge");
        #1; drive_reset(1); clock_check(1,"Second release edge");
        #2; drive_reset(0); #1; verify(0,"Reset between clocks");
        #1; drive_reset(1); clock_check(0,"First edge after pulse");
        #1; drive_reset(1); clock_check(1,"Second edge after pulse");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
