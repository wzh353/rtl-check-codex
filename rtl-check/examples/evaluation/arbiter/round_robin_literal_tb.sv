`timescale 1ns/1ps
module round_robin_literal_tb;
    localparam logic [4:0] PORT_FOUR = 5'b10000;
    logic clk = 0;
    logic rst_n = 0;
    logic [4:0] request = '0;
    logic take = 0;
    wire [4:0] grant;

    round_robin #(.PORTS(5)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        request = PORT_FOUR;
        #1;
        if (grant !== 5'b10000)
            $fatal(1, "Requester 4 did not win the initial grant");

        @(negedge clk);
        request = 5'b10011;
        take = 1;
        #1;
        if (grant !== PORT_FOUR)
            $fatal(1, "Blocked requester 4 lost its grant before the accepting edge: expected=10000 actual=%b", grant);
        @(posedge clk);
        #1;
        if (grant !== 5'b00001)
            $fatal(1, "Round-robin grant did not wrap to requester 0 after accepting requester 4: actual=%b", grant);

        @(negedge clk);
        request = '0;
        #1;
        if (grant !== 0) $fatal(1, "Empty requests must produce no grant");
        $display("ROUND_ROBIN_LITERAL_PASS");
        $finish;
    end
endmodule
