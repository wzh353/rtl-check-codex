module line_store (
    input wire bus_clk, wr_en,
    input wire [7:0] word_addr,
    input wire [15:0] wr_data,
    input wire pixel_clk, pixel_en,
    input wire [8:0] byte_addr,
    output wire [7:0] pixel
);
    reg [15:0] words [0:255] /* synthesis syn_ramstyle="block_ram" */;
    reg [15:0] read_word;
    reg read_high;
    always @(posedge bus_clk)
        if (wr_en) words[word_addr] <= wr_data;
    always @(posedge pixel_clk)
        if (pixel_en) begin
            read_word <= words[byte_addr[8:1]];
            read_high <= byte_addr[0];
        end
    assign pixel = read_high ? read_word[15:8] : read_word[7:0];
endmodule
