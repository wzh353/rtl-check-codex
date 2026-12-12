`timescale 1ns/1ps
module spi_smoke_tb;
    reg clk=0, rst_n=0, cs_n=1, sclk_rise=0, mosi=0;
    wire byte_valid;
    wire [7:0] rx_byte;
    spi_rx dut(.*);
    always #5 clk=!clk;
    task automatic word(input [7:0] value);
        integer i;
        for(i=7;i>=0;i=i-1) begin
            @(negedge clk); rst_n=1; cs_n=0; sclk_rise=1; mosi=value[i];
            @(posedge clk); #1;
            if(byte_valid !== (i==0) || (i==0 && rx_byte!==value))
                $fatal(1,"SPI word %h bit %0d valid=%b actual=%h",value,i,byte_valid,rx_byte);
        end
    endtask
    initial begin
        word(8'ha6); word(8'h3c);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
