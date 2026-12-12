module ram_address_source(output wire [1:0] address);
    (* anyseq *) reg [1:0] selected;
    assign address = selected;
endmodule

module byte_ram_symbolic_formal (
    input wire clk, rst_n,
    output wire rd_valid,
    output wire [15:0] rd_data,
    output reg checked_data = 0
);
    (* anyconst *) reg [1:0] watched_addr;
    (* anyseq *) reg wr_en, rd_en;
    (* anyseq *) reg [1:0] wr_mask;
    (* anyseq *) reg [15:0] wr_data;
    wire [1:0] wr_addr, rd_addr;
    ram_address_source writes(wr_addr);
    ram_address_source reads(rd_addr);
    byte_ram #(.DEPTH(4), .BYTE_LANES(2), .WRITE_FIRST(1)) dut (
        .clk(clk), .rst_n(rst_n), .wr_en(wr_en), .wr_addr(wr_addr),
        .wr_mask(wr_mask), .wr_data(wr_data), .rd_en(rd_en), .rd_addr(rd_addr),
        .rd_valid(rd_valid), .rd_data(rd_data)
    );

    reg started = 0, expected_valid = 0;
    reg [1:0] initialized = 0;
    reg [15:0] watched_word, expected_data;
    reg high_collision = 0, separate_access = 0;
    wire write_watched = rst_n && wr_en && wr_addr == watched_addr;
    wire read_watched = rst_n && rd_en && rd_addr == watched_addr;
    wire [15:0] merged_word = {
        wr_mask[1] ? wr_data[15:8] : watched_word[15:8],
        wr_mask[0] ? wr_data[7:0] : watched_word[7:0]
    };

    initial start_with_reset: assume(!rst_n);

    always @(posedge clk) begin
        started <= 1;
        expected_valid <= rst_n && rd_en;
        checked_data <= read_watched;
        if (write_watched) begin
            watched_word <= merged_word;
            initialized <= initialized | wr_mask;
        end
        if (read_watched)
            expected_data <= write_watched ? merged_word : watched_word;
        high_collision <= read_watched && write_watched && wr_mask == 2'b10 &&
                          watched_word == 16'h1234 && wr_data == 16'hABCD;
        separate_access <= read_watched && wr_en && wr_addr != rd_addr && watched_word == 16'h1234;
    end

    always @* begin
        if (read_watched) initialized_read: assume(&initialized);
        if (started) valid_matches: assert(rd_valid == expected_valid);
        if (checked_data) begin
            low_byte_matches: assert(rd_data[7:0] == expected_data[7:0]);
            high_byte_matches: assert(rd_data[15:8] == expected_data[15:8]);
            forwards_high_byte: cover(high_collision && rd_valid && rd_data == 16'hAB34);
            separates_addresses: cover(separate_access && rd_valid && rd_data == 16'h1234);
        end
    end
endmodule
