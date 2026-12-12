`timescale 1ns/1ps
module spi_wire_matrix_tb #(
    parameter integer SPI_MODE=0, WORD_BITS=8, LSB_FIRST=0
);
    localparam logic IDLE = SPI_MODE >= 2;
    localparam logic TRAILING = SPI_MODE % 2 == 1;
    logic clk=0, rst_n=0, cs_n=1, sclk=IDLE, mosi=0;
    wire rx_valid;
    wire [WORD_BITS-1:0] rx_word;
    spi_wire_rx #(.SPI_MODE(SPI_MODE),.WORD_BITS(WORD_BITS),.LSB_FIRST(LSB_FIRST)) dut (.*);
    always #5 clk = ~clk;
    integer checked = 0;

    task automatic clock_level(input logic level, data, complete, input logic [WORD_BITS-1:0] wanted);
        @(negedge clk);
        mosi=data;
        @(negedge clk);
        sclk=level;
        @(posedge clk);
        #1;
        if (rx_valid !== complete || (complete && rx_word !== wanted))
            $fatal(1,"SPI matrix word=%h valid=%b expected=%h/%b",rx_word,rx_valid,wanted,complete);
        if (complete) checked++;
    endtask

    initial begin
        @(negedge clk);
        rst_n=1;
        for (integer item=0;item<64;item++) begin
            logic [WORD_BITS-1:0] word;
            word = WORD_BITS'(17 + 29 * item);
            @(negedge clk);
            cs_n=0;
            for (integer i=0;i<WORD_BITS;i++) begin
                logic b;
                b=word[LSB_FIRST ? i : WORD_BITS-1-i];
                clock_level(!IDLE,TRAILING ? ~b : b,!TRAILING && i == WORD_BITS-1,word);
                clock_level(IDLE,TRAILING ? b : ~b,TRAILING && i == WORD_BITS-1,word);
            end
            @(negedge clk);
            cs_n=1;
        end
        $display("SPI_MATRIX_PASS words=%0d",checked);
        $finish;
    end
endmodule
