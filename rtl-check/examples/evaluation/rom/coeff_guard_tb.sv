`timescale 1ns/1ps

module coeff_guard_tb;
    logic clk = 0, rst_n = 0, request = 0;
    logic [2:0] address = 0;
    wire valid, bad_address;
    wire signed [11:0] coefficient;
    coeff_rom #(.BANK(1)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        request = 1;
        address = 2;
        @(posedge clk);
        #1;
        if ({valid, bad_address} !== 2'b10 || coefficient !== 12'sd1056)
            $fatal(1, "alternate bank must read a known nonzero starting word");
        @(negedge clk);
        address = 5;
        @(posedge clk);
        #1;
        if ({valid, bad_address} !== 2'b11 || coefficient !== 12'sd0)
            $fatal(1, "invalid lookup must report a zero coefficient actual=%0d", $signed(coefficient));
        @(negedge clk);
        address = 4;
        @(posedge clk);
        #1;
        if ({valid, bad_address} !== 2'b10 || coefficient !== -12'sd1856)
            $fatal(1, "valid lookup after an invalid address must recover");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
