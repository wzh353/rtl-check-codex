`timescale 1ns/1ps
module byte_ram_wave_tb #(parameter integer WRITE_FIRST = 1);
    logic clk = 0;
    initial begin #1; forever #5 clk = ~clk; end

    logic rst_n = 0, wr_en = 0, rd_en = 0;
    logic [1:0] wr_addr = 0, wr_mask = 0, rd_addr = 0;
    logic [15:0] wr_data = 0;
    wire rd_valid;
    wire [15:0] rd_data;
    byte_ram #(.DEPTH(4), .BYTE_LANES(2), .WRITE_FIRST(WRITE_FIRST)) dut (.*);

    event driven, checked;
    reg [8*96-1:0] scene;
    logic expected_valid = 0;
    logic [15:0] expected_data;
    integer edges = 0;
    localparam logic [20:0] NO_WRITE = 0;
    localparam logic [2:0] NO_READ = 0;

    function automatic [20:0] w(input logic [1:0] address, mask, input logic [15:0] data);
        return {1'b1,address,mask,data};
    endfunction

    task automatic step(input [8*96-1:0] label, input logic [20:0] write_cmd, input logic [2:0] read_cmd,
                        input logic [15:0] expected = '0, input logic reset_n = 1);
        @(negedge clk);
        scene = label;
        rst_n = reset_n;
        {wr_en,wr_addr,wr_mask,wr_data} = write_cmd;
        {rd_en,rd_addr} = read_cmd;
        expected_data = expected;
        ->driven;
        @(posedge clk);
        if (rd_valid !== expected_valid || (expected_valid && rd_data !== expected_data))
            $fatal(1, "%0s expected valid=%b data=%b actual valid=%b data=%b",
                   scene, expected_valid, expected_data, rd_valid, rd_data);
        ->checked;
        edges++;
        // Advance past the observer, which samples the same pre-NBA assertion.
        #1;
        expected_valid = rst_n && rd_en;
    endtask

    initial begin
        step("Observe reset", NO_WRITE, NO_READ, '0, 0);
        step("Initialize word zero", w(0,2'b11,16'h1234), NO_READ);
        step("Initialize word one", w(1,2'b11,16'h5678), NO_READ);
        step("Replace only the low byte of word zero", w(0,2'b01,16'hff9a), NO_READ);
        step("Read the word assembled from two writes", NO_WRITE, 3'b100);
        step("Read zero while replacing its high byte", w(0,2'b10,16'hbcff), 3'b100, 16'h129a);
        step("Return the collision result while updating the low byte", w(0,2'b01,16'hffde), NO_READ,
             WRITE_FIRST ? 16'hbc9a : 16'h129a);
        step("An all-zero mask at an X address leaves a read intact", w(2'bx0,2'b00,16'hffff), 3'b100);
        step("An X mask bit leaves the other enabled byte definite", w(0,2'bx1,16'hf056), 3'b100, 16'hbcde);
        step("Read zero again after the partly uncertain write", NO_WRITE, 3'b100, WRITE_FIRST ? 16'hbc56 : 16'hbcde);
        step("Only the high byte of address one may be affected", w(2'bx1,2'b10,16'hffff), 3'b101, 16'hbc56);
        step("Read the possibly written word one again", NO_WRITE, 3'b101, 16'h5678);
        step("Read word zero outside the uncertain address pattern", NO_WRITE, 3'b100, 16'h5678);
        step("Replace the high byte of zero with literal X and Z bits", w(0,2'b10,16'b1010xz01_00000000), NO_READ, 16'hbc56);
        step("Read the exact X and Z bits from the definite write", NO_WRITE, 3'b100);
        step("Return the exact four-state data", NO_WRITE, NO_READ, 16'b1010xz01_01010110);
        $display("BYTE_RAM_WAVE_PASS edges=%0d", edges);
        $finish;
    end
endmodule
