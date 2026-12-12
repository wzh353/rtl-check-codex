`timescale 1ns/1ps

module round_robin_tb;
    localparam integer PORTS = `ARB_PORTS;
    logic clk = 0;
    logic rst_n = 0;
    logic [PORTS-1:0] request = '0;
    logic take = 0;
    wire [PORTS-1:0] grant;

    round_robin #(.PORTS(PORTS)) dut (.*);
    always #5 clk = ~clk;

    task automatic check_cycle(input logic [PORTS-1:0] req,
                               input logic accept,
                               input logic [PORTS-1:0] expected,
                               input string scenario);
        @(negedge clk);
        request = req;
        take = accept;
        #1;
        if (grant !== expected)
            $fatal(1, "%s ports=%0d requests=%b take=%b expected=%b actual=%b",
                   scenario, PORTS, request, take, expected, grant);
        @(posedge clk);
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        check_cycle('1, 0, 1, "initial grant");
        check_cycle('1, 0, 1, "stalled grant changed");
        for (integer k = 0; k < 3 * PORTS; k = k + 1)
            check_cycle('1, 1, 1 << (k % PORTS), "round-robin order");

        if (PORTS >= 3) begin
            @(negedge clk);
            rst_n = 0;
            request = '0;
            @(negedge clk);
            rst_n = 1;
            check_cycle(1 << (PORTS - 2), 1, 1 << (PORTS - 2), "choose a sparse request");
            check_cycle(2, 1, 2, "sparse wrap missed requester");
        end
        check_cycle('0, 1, '0, "empty request vector");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
