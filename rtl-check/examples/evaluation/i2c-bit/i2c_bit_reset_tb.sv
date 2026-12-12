`timescale 1ns/1ps

module i2c_bit_reset_tb;
    logic clk = 0, rst_n = 0;
    logic req_valid = 0, tx_bit = 0;
    wire req_ready, bit_valid, sampled_sda, arbitration_lost;
    tri1 scl, sda;
    logic stretch_on = 1;
    assign scl = stretch_on ? 1'b0 : 1'bz;
    i2c_bit dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        req_valid = 1;
        @(negedge clk);
        req_valid = 0;
        @(negedge clk);
        if ({req_ready, bit_valid, scl, sda} !== 4'b0000)
            $fatal(1, "expected a stretched zero bit in progress");
        req_valid = 1;
        rst_n = 0;
        @(posedge clk);
        #1;
        if ({req_ready, bit_valid, sda} !== 3'b101)
            $fatal(1, "reset did not release SDA during a stretched bit");
        @(negedge clk);
        req_valid = 0;
        rst_n = 1;
        stretch_on = 0;
        @(posedge clk);
        #1;
        if ({req_ready, bit_valid, scl, sda} !== 4'b1001)
            $fatal(1, "releasing a peer stretch after reset must not complete the former bit");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
