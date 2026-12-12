`ifdef __ICARUS__
`define SPI_WAVE_TICK $simtime()
`else
`timescale 1fs/1fs
`define SPI_WAVE_TICK $time
`endif
module spi_wire_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(spi_wire_tb.driven) begin
        drove_at = `SPI_WAVE_TICK;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,cs_n=%b,sclk=%b,mosi=%b,miso=%b",
                 drove_at,spi_wire_tb.rst_n,spi_wire_tb.cs_n,spi_wire_tb.sclk,spi_wire_tb.mosi,spi_wire_tb.miso);
    end
    always @(spi_wire_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%0s|receiver|rx_valid=%b,rx_word=%b|rx_valid=%b,rx_word=%b",
                 drove_at,`SPI_WAVE_TICK,spi_wire_tb.scene,spi_wire_tb.expected_valid,spi_wire_tb.expected_word,
                 spi_wire_tb.rx_valid,spi_wire_tb.rx_word);
endmodule
`undef SPI_WAVE_TICK
