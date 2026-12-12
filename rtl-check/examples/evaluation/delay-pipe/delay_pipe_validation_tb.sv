`timescale 1ns/1ps
module delay_pipe_validation_tb;
    reg clk = 0, rst_n, in_valid;
    reg [3:0] in_data;
    wire out_valid;
    wire [3:0] out_data;
    reg [5:0] first_drive, second_drive;
    integer pair_index;
    delay_pipe dut (.*);

    task automatic check_edge(input [5:0] stimulus, input [4:0] expected);
        {rst_n, in_valid, in_data} = stimulus;
        #1 clk = 1;
        #1;
        if ({out_valid, out_data} !== expected)
            $fatal(1, "input pair %0d expected valid/data=%05b, got %05b",
                pair_index, expected, {out_valid, out_data});
        clk = 0;
    endtask

    initial begin
        for (pair_index = 0; pair_index < 4096; pair_index = pair_index + 1) begin
            {first_drive, second_drive} = pair_index[11:0];
            check_edge(6'd0, 5'd0);
            check_edge(first_drive, 5'd0);
            check_edge(second_drive, (first_drive[5] && second_drive[5]) ? first_drive[4:0] : 5'd0);
        end
        $display("CHECKED_PAIRS %0d", pair_index);
        $display("PIPE_VALIDATION_PASS");
        $finish;
    end
endmodule
