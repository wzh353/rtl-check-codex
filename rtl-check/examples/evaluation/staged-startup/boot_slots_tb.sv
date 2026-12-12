`timescale 1ns/1ps
module boot_slots_tb;
    reg clk = 0, por_n = 0, init_aux = 1, push = 0;
    reg [1:0] data = 2'b10;
    wire ready;
    wire [1:0] slot;
    boot_slots dut(.*);

    task automatic clock_once();
        #5; clk = 1;
        #5; clk = 0;
    endtask

    initial begin
        clock_once();
        por_n = 1; init_aux = 0; data = 2'b01;
        clock_once();
        init_aux = 1; data = 2'b11;
        clock_once();
        init_aux = 0;
        #1;
        if ({ready, slot} !== 3'b100) $fatal(1, "Auxiliary startup must initialize the slot after ready");
        $display("BOOT_SLOT_PASS");
        $finish;
    end
endmodule
