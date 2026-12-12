`timescale 1ns/1ps
module coverage_slot_tb;
    reg clk=0, rst_n=0, in_valid=0, out_ready=1;
    reg [3:0] in_data=0;
    wire in_ready, out_valid;
    wire [3:0] out_data;
    coverage_slot dut(.*);

    task automatic cycle();
        #5; clk=1;
        #5; clk=0;
    endtask

    initial begin
        cycle();
        rst_n=1; in_valid=1; in_data=4'h7; out_ready=0;
        cycle();
        if ({in_ready,out_valid,out_data} !== {2'b01,4'h7}) $fatal(1,"Expected full slot and backpressure");
        cycle();
        if ({in_ready,out_valid,out_data} !== {2'b01,4'h7}) $fatal(1,"Stalled payload changed");
        out_ready=1;
        cycle();
        in_valid=0;
        cycle();
        if (out_valid !== 1'b0) $fatal(1,"Expected the slot to drain");
        $display("COVERAGE_SLOT_PASS");
        $finish;
    end
endmodule
