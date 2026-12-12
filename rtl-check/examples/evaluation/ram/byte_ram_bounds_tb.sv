`timescale 1ns/1ps

module byte_ram_bounds_tb #(parameter integer DEPTH = 5) ();
    localparam integer AW = DEPTH > 1 ? $clog2(DEPTH) : 1;
    logic clk = 0;
    logic rst_n = 0;
    logic wr_en = 0, rd_en = 0;
    logic wr_mask = 0;
    logic [AW-1:0] wr_addr = 0, rd_addr = 0;
    logic [7:0] wr_data = 0;
    wire rd_valid;
    wire [7:0] rd_data;

    byte_ram #(.DEPTH(DEPTH), .BYTE_LANES(1)) dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        wr_en = 1;
        wr_mask = 1;
        wr_data = 8'h89;
        @(negedge clk);
        wr_addr = AW'(DEPTH);
        wr_data = 8'hac;
        rd_en = 1;
        @(posedge clk);
        #1;
        if (rd_valid !== 1'b1 || rd_data !== 8'h89)
            $fatal(1, "invalid write did not leave the legal word intact");
        @(negedge clk);
        wr_en = 0;
        rd_addr = AW'(DEPTH);
        @(posedge clk);
        #1;
        if (rd_valid !== 1'b0 || rd_data !== 8'h89)
            $fatal(1, "invalid read fabricated a response valid=%b data=%02h", rd_valid, rd_data);
        @(negedge clk);
        rd_addr = 0;
        @(posedge clk);
        #1;
        if (rd_valid !== 1'b1 || rd_data !== 8'h89)
            $fatal(1, "word changed after an invalid transaction");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
