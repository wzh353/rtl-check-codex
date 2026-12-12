`timescale 1ns/1ps
module stream_pass_tb;
    reg clk = 0, rst_n, in_valid, in_last, out_ready;
    reg [3:0] in_data;
    wire in_ready, out_valid, out_last;
    wire [3:0] out_data;
    stream_pass dut (.*);

    task automatic cycle(input reset_n, valid, ready, input [4:0] word);
        {rst_n, in_valid, out_ready, in_last, in_data} = {reset_n, valid, ready, word};
        #1;
        if ({in_ready, out_valid} !== {ready, (reset_n && valid)})
            $fatal(1, "handshake mismatch for word %02h", word);
        if (out_valid && {out_last, out_data} !== word)
            $fatal(1, "stream data mismatch for word %02h", word);
        #4 clk = 1;
        #5 clk = 0;
    endtask

    initial begin
        cycle(0, 0, 0, 5'h00);
        cycle(1, 1, 0, 5'h07);
        cycle(1, 1, 0, 5'h07);
        cycle(1, 1, 1, 5'h07);
        cycle(1, 1, 1, 5'h13);
        cycle(1, 0, 1, 5'h00);
        cycle(1, 1, 0, 5'h04);
        cycle(0, 0, 0, 5'h00);
        cycle(1, 1, 1, 5'h12);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule

