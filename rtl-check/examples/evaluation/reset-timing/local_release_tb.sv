`timescale 1ns/1ps
module local_release_tb;
    reg clk=0, arst_n=1;
    reg [1:0] data=0, expected=0;
    wire [1:0] capture;
    wire release_n;
    integer age=0, checks=0, word;

    local_release dut(.*);
    task automatic verify;
        #1;
        if ({release_n,capture} !== {(age >= 2),expected})
            $fatal(1, "age=%0d data=%b release=%b capture=%b want=%b",age,data,release_n,capture,expected);
        checks=checks+1;
    endtask
    task automatic assert_reset;
        arst_n=0; age=0; expected=0; verify;
    endtask
    task automatic cycle(input [1:0] next_data);
        clk=0; data=next_data; #9; verify;
        clk=1;
        if (age >= 2) expected=data;
        if (arst_n) age=age+1;
        verify; #9;
    endtask

    initial begin
        assert_reset;
        cycle(2'b11);
        arst_n=1; verify;
        cycle(2'b10);
        assert_reset;  // interrupt release with clk stopped high
        arst_n=1; verify;
        cycle(2'b01);
        cycle(2'b11);  // local release, no capture yet
        for(word=0;word<4;word=word+1) cycle(word[1:0]);
        clk=0; #3;
        assert_reset;  // both outputs must clear before the next edge
        if (checks != 21) $fatal(1, "Unexpected check count %0d",checks);
        $display("LOCAL_RELEASE_PASS samples=%0d",checks);
        $finish;
    end
endmodule
