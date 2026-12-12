`timescale 1ns/1ps
module spi_wire_tb #(
    parameter integer SPI_MODE=0, WORD_BITS=8, LSB_FIRST=0
);
    localparam logic IDLE = SPI_MODE >= 2;
    localparam logic TRAILING = SPI_MODE % 2 != 0;
    logic clk = 0, rst_n = 0, cs_n = 1, sclk = IDLE, mosi = 0, miso = 1'bz;
    wire rx_valid;
    wire [WORD_BITS-1:0] rx_word;
    spi_wire_rx #(.SPI_MODE(SPI_MODE),.WORD_BITS(WORD_BITS),.LSB_FIRST(LSB_FIRST)) dut (
        .clk(clk),.rst_n(rst_n),.cs_n(cs_n),.sclk(sclk),.mosi(mosi),.rx_valid(rx_valid),.rx_word(rx_word)
    );
    always #5 clk = ~clk;
    event driven, checked;
    reg [8*80-1:0] scene;
    logic expected_valid = 0;
    logic [WORD_BITS-1:0] expected_word = '0;
    integer received = 0;

    task automatic step(input [8*80-1:0] label, input logic reset_n, select_n, clock_level, data, peer,
                        input logic emit = 0, input logic [WORD_BITS-1:0] word = '0);
        @(negedge clk);
        scene = label;
        {rst_n,cs_n,sclk,mosi,miso} = {reset_n,select_n,clock_level,data,peer};
        expected_valid = emit;
        if (!reset_n) expected_word = '0;
        else if (emit) expected_word = word;
        ->driven;
        @(posedge clk);
        #1;
        if (rx_valid !== expected_valid || rx_word !== expected_word)
            $fatal(1, "%0s mode=%0d expected valid=%b word=%h actual valid=%b word=%h",
                   scene, SPI_MODE, expected_valid, expected_word, rx_valid, rx_word);
        ->checked;
        if (emit) received++;
    endtask

    task automatic send_bit(input logic data, peer, emit, input logic [WORD_BITS-1:0] word,
                            input logic change_at_sample = 0);
        logic setup_bit;
        setup_bit = change_at_sample ? ~data : data;
        step("Set data before the leading edge", 1,0,IDLE,TRAILING ? ~data : setup_bit,peer);
        step("Leading edge", 1,0,!IDLE,TRAILING ? ~data : data,peer,!TRAILING && emit,word);
        step("Set data before the trailing edge", 1,0,!IDLE,TRAILING ? setup_bit : ~data,peer);
        step("Trailing edge", 1,0,IDLE,TRAILING ? data : ~data,peer,TRAILING && emit,word);
    endtask

    task automatic send_word(input logic [WORD_BITS-1:0] word, peer, input integer ambiguous_index = -1);
        for (integer i=0; i<WORD_BITS; i++) begin
            integer position;
            position = LSB_FIRST ? i : WORD_BITS-1-i;
            send_bit(word[position],peer[position],i == WORD_BITS-1,word,i == ambiguous_index);
        end
    endtask

    initial begin
        step("Reset at the SCLK idle level",0,1,IDLE,0,1'bz);
        step("Select the two-word transaction",1,0,IDLE,0,1'bz);
        send_word(WORD_BITS'(9'h196), WORD_BITS'(8'b01z0x111));
        send_word(WORD_BITS'(8'b10x1z010), WORD_BITS'(8'h69));
        step("Deselect without a clock edge",1,1,IDLE,0,1'bz);
        step("Select a partial word",1,0,IDLE,0,1'bz);
        send_bit(1,0,0,'0);
        send_bit(0,1,0,'0);
        send_bit(1,1,0,'0);
        step("Deselect and drop three bits",1,1,IDLE,0,1'bz);
        step("Select before a mid-word reset",1,0,IDLE,0,1'bz);
        send_bit(0,1,0,'0);
        send_bit(1,0,0,'0);
        for (integer extra = 2; extra < WORD_BITS - 3; extra++)
            send_bit(extra[0],0,0,'0);
        step("Reset during the partial word",0,0,IDLE,0,1'bz);
        step("Release reset with CS inactive",1,1,IDLE,0,1'bz);
        step("Select one word with a same-timestamp data change",1,0,IDLE,0,1'bz);
        send_word(WORD_BITS'(8'ha5), WORD_BITS'(8'h5a),2);
        step("Close the word with the ambiguous bit",1,1,IDLE,0,1'bz);
        step("Select before an unknown clock level",1,0,IDLE,0,1'bz);
        send_bit(1,1,0,'0);
        step("Unknown clock interrupts the selected transaction",1,0,1'bx,0,0);
        step("Deselect and return to idle",1,1,IDLE,0,1'bz);
        step("Fresh frame before receiver reset",1,0,IDLE,0,1'bz);
        send_word(WORD_BITS'(8'h53), WORD_BITS'(8'hca));
        step("Deselect before the receiver reset",1,1,IDLE,0,1'bz);
        step("Reset to re-anchor word publication",0,1,IDLE,0,1'bz);
        step("Final isolated transaction",1,0,IDLE,0,1'bz);
        send_word(WORD_BITS'(8'h8e), WORD_BITS'(8'h71));
        // The physical selection closes after the final assertion sample.
        @(negedge clk);
        cs_n = 1;
        #6;
        $display("SPI_WIRE_PASS words=%0d",received);
        $finish;
    end
endmodule
