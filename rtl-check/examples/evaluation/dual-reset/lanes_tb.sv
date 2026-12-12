`timescale 1ns/1ps
module lanes_tb;
    reg clk=0, rst_n=0, aux_reset=1, enable=0, data=0;
    wire left_pin, right_pin;
    lanes dut(.*);

    initial begin
        #5; clk=1;
        #1;
        if ({left_pin,right_pin} !== 2'b01) $fatal(1,"Startup must reset both lanes");
        #4; clk=0; rst_n=1; aux_reset=0;
        #1;
        if ({left_pin,right_pin} !== 2'b01) $fatal(1,"Outputs must hold on reset release");
        $display("LANES_PASS");
        $finish;
    end
endmodule
