module spi_formal (
    input wire clk,rst_n,cs_n,sclk_rise,mosi,
    output wire byte_valid, output wire [7:0] rx_byte
);
    spi_rx dut(.*);
    reg seen=0, due, aborted, recovered;
    reg [7:0] slot, partial, word;
    wire [7:0] placed=mosi ? (partial|slot) : (partial&~slot);

    always @(posedge clk) begin
        if (!seen) first_reset: assume (!rst_n);
        if (seen) begin
            pulse_matches: assert (byte_valid==due);
            held_word: assert (rx_byte==word);
            if ($past(rst_n && !cs_n && !sclk_rise))
                idle_edge: assert (!byte_valid && rx_byte==$past(rx_byte));
            ordinary_byte: cover (rst_n && due && word==8'h96 && byte_valid);
            resumed_byte: cover (rst_n && due && recovered && word==8'h69 && byte_valid);
        end
        seen <= 1;
        due <= 0;
        recovered <= 0;
        if (!rst_n) begin
            slot<=8'h80; partial<=0; word<=0; aborted<=0;
        end else if (cs_n) begin
            if (slot!=8'h80) aborted<=1;
            slot<=8'h80;
        end else if (sclk_rise) begin
            partial<=placed;
            slot<={slot[0],slot[7:1]};
            if (slot[0]) begin
                word<=placed; due<=1; recovered<=aborted; aborted<=0;
            end
        end
    end
endmodule
