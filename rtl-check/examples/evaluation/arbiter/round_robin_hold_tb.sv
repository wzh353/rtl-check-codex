`timescale 1ns/1ps

module round_robin_hold_tb;
    logic clk = 0;
    logic rst_n = 0;
    logic [4:0] request = 0;
    logic take = 0;
    wire [4:0] grant;

    round_robin #(.PORTS(5)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        request = 5'b00100;
        #1;
        if (grant !== 5'b00100) $fatal(1, "expected requester 2 to be selected");

        @(negedge clk);
        request = 5'b00101;
        #1;
        if (grant !== 5'b00100)
            $fatal(1, "new requester displaced a blocked grant expected=00100 actual=%b", grant);
        take = 1;

        @(negedge clk);
        request = 5'b00001;
        #1;
        if (grant !== 5'b00001) $fatal(1, "blocked grant did not release after transfer");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
