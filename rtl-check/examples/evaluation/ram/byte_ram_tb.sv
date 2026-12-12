`timescale 1ns/1ps

module byte_ram_tb #(
    parameter integer DEPTH = 3,
    parameter integer BYTE_LANES = 2,
    parameter integer WRITE_FIRST = 0
) ();
    localparam integer AW = DEPTH > 1 ? $clog2(DEPTH) : 1;
    localparam integer DW = 8 * BYTE_LANES;
    logic clk = 0;
    logic rst_n = 0;
    logic wr_en = 0, rd_en = 0;
    logic [AW-1:0] wr_addr = 0, rd_addr = 0;
    logic [BYTE_LANES-1:0] wr_mask = 0;
    logic [DW-1:0] wr_data = 0;
    wire rd_valid;
    wire [DW-1:0] rd_data;
    logic [DW-1:0] previous, patch_word, merged;
    integer expected_parameter;

    byte_ram #(.DEPTH(DEPTH), .BYTE_LANES(BYTE_LANES), .WRITE_FIRST(WRITE_FIRST)) dut (.*);
    always #5 clk = ~clk;

    function automatic [DW-1:0] pattern(input integer number);
        logic [DW-1:0] word;
        for (integer lane = 0; lane < BYTE_LANES; lane = lane + 1)
            word[8*lane +: 8] = 8'(number * 19 + lane * 37 + 4);
        return word;
    endfunction

    task automatic cycle(input logic write_word, input integer write_address,
                         input logic [BYTE_LANES-1:0] mask, input logic [DW-1:0] data,
                         input logic read_word, input integer read_address,
                         input logic [DW-1:0] expected, input string scenario);
        @(negedge clk);
        wr_en = write_word;
        wr_addr = AW'(write_address);
        wr_mask = mask;
        wr_data = data;
        rd_en = read_word;
        rd_addr = AW'(read_address);
        @(posedge clk);
        #1;
        if (rd_valid !== read_word || (read_word && rd_data !== expected))
            $fatal(1, "%s depth=%0d lanes=%0d mode=%0d addr=%0d expected=%0h actual=%0h valid=%b",
                   scenario, DEPTH, BYTE_LANES, WRITE_FIRST, read_address, expected, rd_data, rd_valid);
    endtask

    initial begin
        if (!$value$plusargs("EXPECT_DEPTH=%d", expected_parameter) || DEPTH != expected_parameter)
            $fatal(1, "wrong elaborated DEPTH: %0d", DEPTH);
        if (!$value$plusargs("EXPECT_LANES=%d", expected_parameter) || BYTE_LANES != expected_parameter)
            $fatal(1, "wrong elaborated BYTE_LANES: %0d", BYTE_LANES);
        if (!$value$plusargs("EXPECT_MODE=%d", expected_parameter) || WRITE_FIRST != expected_parameter)
            $fatal(1, "wrong elaborated WRITE_FIRST: %0d", WRITE_FIRST);
        $display("RAM depth=%0d lanes=%0d write_first=%0d", DEPTH, BYTE_LANES, WRITE_FIRST);
        @(negedge clk);
        rst_n = 1;
        for (integer address = 0; address < DEPTH; address = address + 1)
            cycle(1, address, '1, pattern(address), 0, 0, '0, "initial write");
        for (integer address = 0; address < DEPTH; address = address + 1)
            cycle(0, 0, '0, '0, 1, address, pattern(address), "address readback mismatch");

        if (DEPTH > 1)
            cycle(1, 0, '1, pattern(12), 1, DEPTH-1, pattern(DEPTH-1), "different-address collision");

        previous = pattern(DEPTH-1);
        patch_word = pattern(9);
        merged = previous;
        merged[7:0] = patch_word[7:0];
        cycle(1, DEPTH-1, 1, patch_word, 1, DEPTH-1, WRITE_FIRST != 0 ? merged : previous, "same-address mode mismatch");
        cycle(0, 0, '0, '0, 1, DEPTH-1, merged, "masked content mismatch");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
