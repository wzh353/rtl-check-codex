`timescale 1ns/1ps
module sticky_status_tb;
    reg clk = 0, rst_n = 0, request = 0, clear_pending = 0;
    wire [1:0] status;
    reg [1:0] expected;
    reg nba_marker = 0;
    string scene;
    event drove, checked_status;
    sticky_status dut (.*);

    task automatic check_now(input [1:0] value, input string label_text);
        expected = value;
        scene = label_text;
        -> checked_status;
        if (status !== expected)
            $fatal(1, "scene=%s expected=%b actual=%b", scene, expected, status);
        #0; // Let event monitors read the exact value used by this assertion.
    endtask

    task automatic drive(input reset_n, live, clear_bit);
        {rst_n, request, clear_pending} = {reset_n, live, clear_bit};
        -> drove;
        #0; // Let the combinational low status bit follow the input.
    endtask

    initial begin
        #5 clk = 1;
        #1 clk = 0;
        #4 drive(1, 1, 1);
        clk = 1;
        nba_marker <= ~nba_marker;
        check_now(2'b01, "Live request before latch");
        @(nba_marker);
        #0; // The pending register update and its combinational status have settled.
        check_now(2'b11, "New request wins over clear");
        #1 clk = 0;
        #9 drive(1, 0, 0);
        check_now(2'b10, "Pending with live input low");
        #1 drive(1, 1'bz, 0);
        check_now(2'b1z, "Live high impedance");
        #1 drive(1, 1'bx, 0);
        check_now(2'b1x, "Live unknown");
        #3 drive(1, 0, 1);
        clk = 1;
        nba_marker <= ~nba_marker;
        check_now(2'b10, "Before clearing pending");
        @(nba_marker);
        #0;
        check_now(2'b00, "Pending cleared");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
