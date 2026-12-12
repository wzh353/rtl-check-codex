module spi_rx (
    input wire clk, rst_n, cs_n, sclk_rise, mosi,
    output reg byte_valid, output reg [7:0] rx_byte
);
    reg [2:0] bit_count;
    reg [7:0] shift;
    always @(posedge clk) begin
        if (!rst_n) begin
            bit_count <= 0;
            shift <= 0;
            byte_valid <= 0;
            rx_byte <= 0;
        end else begin
            byte_valid <= 0;
            if (cs_n) begin
                bit_count <= 0;
            end else if (sclk_rise) begin
                shift <= {shift[6:0],mosi};
                bit_count <= bit_count + 1'b1;
                if (bit_count == 7) begin
                    rx_byte <= {shift[6:0],mosi};
                    byte_valid <= 1;
                end
            end
        end
    end
endmodule
