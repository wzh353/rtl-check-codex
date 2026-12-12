`timescale 1ns/1ps
module reset_smoke_tb;
    reg clk=0, arst_n=0;
    wire released;
    reset_release dut(.*);

    initial begin
        #5; clk=1;
        #1; if (released !== 1'b0) $fatal(1,"Reset edge failed");
        #4; clk=0; arst_n=1;
        #5; clk=1;
        #5; clk=0;
        #5; clk=1;
        #1; if (released !== 1'b1) $fatal(1,"Two-edge release failed");
        $display("RESET_SMOKE_PASS");
        $finish;
    end
endmodule
