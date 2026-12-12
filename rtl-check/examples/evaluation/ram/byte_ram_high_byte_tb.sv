`timescale 1ns/1ps

module byte_ram_high_byte_tb #(
    parameter integer BYTE_LANES = 4,
    parameter integer WRITE_FIRST = 1
) ();
    localparam integer DEPTH = 3;
    localparam integer WORD_BITS = 8 * BYTE_LANES;
    localparam logic [WORD_BITS-1:0] INITIAL_WORD = {BYTE_LANES{8'h3c}};
    localparam logic [WORD_BITS-1:0] UPDATED_WORD = {8'hb7, {(BYTE_LANES-1){8'h3c}}};
    localparam logic [WORD_BITS-1:0] COLLISION_WORD = WRITE_FIRST ? UPDATED_WORD : INITIAL_WORD;

    logic clk = 0, rst_n = 0;
    logic wr_en = 0, rd_en = 0;
    logic [1:0] wr_addr = 2'd1, rd_addr = 2'd1;
    logic [BYTE_LANES-1:0] wr_mask = '0;
    logic [WORD_BITS-1:0] wr_data = '0;
    wire rd_valid;
    wire [WORD_BITS-1:0] rd_data;

    byte_ram #(.DEPTH(DEPTH), .BYTE_LANES(BYTE_LANES), .WRITE_FIRST(WRITE_FIRST)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        wr_en = 1;
        wr_mask = '1;
        wr_data = INITIAL_WORD;

        @(negedge clk);
        wr_mask = '0;
        wr_mask[BYTE_LANES-1] = 1;
        wr_data = {BYTE_LANES{8'hb7}};
        rd_en = 1;
        @(posedge clk);
        #1;
        if (rd_valid !== 1'b1 || rd_data !== COLLISION_WORD)
            $fatal(1, "high-byte collision lanes=%0d mode=%0d expected=%h actual=%h valid=%b",
                   BYTE_LANES, WRITE_FIRST, COLLISION_WORD, rd_data, rd_valid);

        @(negedge clk);
        wr_en = 0;
        @(posedge clk);
        #1;
        if (rd_valid !== 1'b1 || rd_data !== UPDATED_WORD)
            $fatal(1, "high-byte readback lanes=%0d mode=%0d expected=%h actual=%h valid=%b",
                   BYTE_LANES, WRITE_FIRST, UPDATED_WORD, rd_data, rd_valid);
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
