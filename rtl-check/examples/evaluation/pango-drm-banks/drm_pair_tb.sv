`timescale 1ns/1ps
module drm_pair_tb;
    logic clk = 0, wr_en = 0, rd_en = 0;
    logic [4:0] wr_addr = 0, rd_addr = 0;
    logic [15:0] left_in = 0, right_in = 0;
    wire [15:0] left_out, right_out;
    logic [15:0] expected_left, expected_right;
    integer samples = 0;
    string scenario;
    drm_pair dut(clk, wr_en, rd_en, wr_addr, rd_addr, left_in, right_in, left_out, right_out);
    always #50 clk = ~clk;

    task automatic prime(input [4:0] addr, input [15:0] left, right);
        @(negedge clk);
        {wr_en, rd_en, wr_addr, rd_addr, left_in, right_in} = {1'b1, 1'b0, addr, 5'd0, left, right};
    endtask

    task automatic step(input string label_text, input logic wr, rd, input logic [4:0] wa, ra,
        input logic [15:0] left, right, old_lane, new_lane);
        @(negedge clk);
        {wr_en, rd_en, wr_addr, rd_addr, left_in, right_in} = {wr, rd, wa, ra, left, right};
        @(posedge clk);
        #20;
        scenario = label_text;
        expected_left = old_lane;
        expected_right = new_lane;
        samples = samples + 1;
        if (left_out !== expected_left || right_out !== expected_right)
            $fatal(1, "%s got %04h/%04h expected %04h/%04h", scenario, left_out, right_out, expected_left, expected_right);
    endtask

    initial begin
        prime(31, 16'h1234, 16'hbca0);
        prime(0, 16'h8765, 16'h4321);
        step("Read last address", 0, 1, 0, 31, 0, 0, 16'h1234, 16'hbca0);
        step("Same-address read and write", 1, 1, 31, 31, 16'h1357, 16'hbeef, 16'h1234, 16'hbeef);
        step("Hold on write only", 1, 0, 0, 0, 16'hcafe, 16'h4320, 16'h1234, 16'hbeef);
        step("Different read and write addresses", 1, 1, 31, 0, 16'h3333, 16'h5555, 16'hcafe, 16'h4320);
        step("Read updated last address", 0, 1, 0, 31, 0, 0, 16'h3333, 16'h5555);
        $display("DRM_PUBLIC samples=%0d", samples);
        $finish;
    end
endmodule
