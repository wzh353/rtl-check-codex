`timescale 1ns/1ps
module delay_pipe_tb;
    reg clk = 0, rst_n, in_valid;
    reg [3:0] in_data;
    wire out_valid;
    wire [3:0] out_data;
    delay_pipe dut (.*);

    task automatic cycle(input reset_n, valid_now, input [3:0] data_now, input [4:0] expected);
        rst_n = reset_n;
        in_valid = valid_now;
        in_data = data_now;
        #4 clk = 1;
        #1;
        if ({out_valid, out_data} !== expected)
            $fatal(1, "expected valid/data=%05b, got %05b", expected, {out_valid, out_data});
        #5 clk = 0;
    endtask

    initial begin
        cycle(0, 0, 4'h0, 5'h00);
        cycle(1, 1, 4'h7, 5'h00);
        cycle(1, 0, 4'h4, 5'h17);
        cycle(1, 1, 4'h2, 5'h04);
        cycle(1, 1, 4'ha, 5'h12);
        cycle(0, 1, 4'hb, 5'h00);
        cycle(1, 0, 4'h5, 5'h00);
        cycle(1, 1, 4'hc, 5'h05);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
