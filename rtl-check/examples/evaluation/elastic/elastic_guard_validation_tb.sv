`timescale 1ns/1ps
module elastic_guard_validation_tb;
    reg clk = 0, rst_n, in_valid, in_last, out_ready;
    reg [7:0] in_data;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    integer index;
    elastic_stage dut (.*);

    task automatic advance(input reset_n, valid, ready, input [8:0] word);
        {rst_n, in_valid, out_ready, in_last, in_data} = {reset_n, valid, ready, word};
        #1 clk = 1;
        #1 clk = 0;
    endtask

    task automatic check_held(input [8:0] word);
        if ({in_ready, out_valid} !== 2'b01 || {out_last, out_data} !== word)
            $fatal(1, "stalled word %03h got ready=%b valid=%b payload=%03h",
                word, in_ready, out_valid, {out_last, out_data});
    endtask

    initial begin
        for (index = 0; index < 512; index = index + 1) begin
            advance(0, 0, 0, 9'd0);
            advance(1, 1, 0, index[8:0]);
            check_held(index[8:0]);
            advance(1, 1, 0, ~index[8:0]);
            check_held(index[8:0]);
            advance(1, 0, 1, 9'd0);
            if ({in_ready, out_valid} !== 2'b10)
                $fatal(1, "receiver did not retire word %03h", index[8:0]);
        end
        $display("CHECKED_PAYLOADS %0d", index);
        $display("GUARD_VALIDATION_PASS");
        $finish;
    end
endmodule
