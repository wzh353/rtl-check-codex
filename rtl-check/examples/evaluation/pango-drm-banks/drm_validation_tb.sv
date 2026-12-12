`timescale 1ns/1ps
module drm_validation_tb;
    logic clk = 0, wr_en = 0, rd_en = 0;
    logic [4:0] wr_addr = 0, rd_addr = 0;
    logic [15:0] left_in = 0, right_in = 0;
    wire [15:0] left_out, right_out;
    logic [15:0] left_table [0:31], right_table [0:31];
    logic [15:0] expected_left, expected_right;
    bit ready = 0;
    int pairs = 0, holds = 0;
    drm_pair dut(clk, wr_en, rd_en, wr_addr, rd_addr, left_in, right_in, left_out, right_out);
    always #5 clk = ~clk;

    task automatic cycle(input bit read_it, input logic [4:0] wa, ra, input logic [15:0] ldata, rdata);
        @(negedge clk);
        {wr_en, rd_en, wr_addr, rd_addr, left_in, right_in} = {1'b1, read_it, wa, ra, ldata, rdata};
        if (read_it) begin
            expected_left = left_table[ra];
            expected_right = wa == ra ? rdata : right_table[ra];
            ready = 1;
            pairs++;
        end else if (ready) begin
            holds++;
        end
        left_table[wa] = ldata;
        right_table[wa] = rdata;
        @(posedge clk);
        #1;
        if (ready && (left_out !== expected_left || right_out !== expected_right))
            $fatal(1, "Memory observation %0d got %04h/%04h expected %04h/%04h", pairs, left_out, right_out, expected_left, expected_right);
    endtask

    initial begin
        for (int i = 0; i < 32; i++) cycle(0, i, 0, 16'h1100 + i, 16'hee00 - i);
        for (int wa = 0; wa < 32; wa++) begin
            for (int ra = 0; ra < 32; ra++)
                cycle(1, wa, ra, 16'h1357 ^ (wa * 193 + ra * 37), 16'hace0 ^ (ra * 157 + wa * 53));
            cycle(0, wa, wa, 16'h5a00 + wa, 16'ha500 - wa);
        end
        $display("DRM_VALIDATED pairs=%0d holds=%0d", pairs, holds);
        $finish;
    end
endmodule
