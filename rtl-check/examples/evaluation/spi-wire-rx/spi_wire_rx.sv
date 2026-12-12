module spi_wire_rx #(
    parameter integer SPI_MODE = 0,
    parameter integer WORD_BITS = 8,
    parameter integer LSB_FIRST = 0
) (
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 cs_n,
    input  logic                 sclk,
    input  logic                 mosi,
    output logic                 rx_valid,
    output logic [WORD_BITS-1:0] rx_word
);
    localparam logic IDLE = SPI_MODE >= 2;
    localparam logic SAMPLE_RISING = SPI_MODE == 0 || SPI_MODE == 3;
    localparam integer COUNT_BITS = WORD_BITS > 1 ? $clog2(WORD_BITS) : 1;
    logic prev_sclk;
    logic [COUNT_BITS-1:0] bit_count;
    logic [WORD_BITS-1:0] shift, shifted_bit;
    wire sample = SAMPLE_RISING ? (!prev_sclk && sclk) : (prev_sclk && !sclk);

    always_comb begin
        if (LSB_FIRST) begin
            shifted_bit = shift >> 1;
            shifted_bit[WORD_BITS-1] = mosi;
        end else begin
            shifted_bit = shift << 1;
            shifted_bit[0] = mosi;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            prev_sclk <= IDLE;
            bit_count <= 0;
            shift <= 0;
            rx_valid <= 0;
            rx_word <= 0;
        end else begin
            prev_sclk <= sclk;
            rx_valid <= 0;
            if (cs_n) begin
                bit_count <= 0;
            end else if (sample) begin
                shift <= shifted_bit;
                if (bit_count == COUNT_BITS'(WORD_BITS-1)) begin
                    bit_count <= 0;
                    rx_valid <= 1;
                    rx_word <= shifted_bit;
                end else begin
                    bit_count <= bit_count + 1'b1;
                end
            end
        end
    end
endmodule
