module table_pair (
    input wire clk, wr_en, wr_shadow, rd_en,
    input wire [6:0] wr_addr, rd_main, rd_shadow,
    input wire [7:0] wr_data,
    output wire [7:0] main_q, shadow_q
);
    localparam MAIN_IN_BLOCK_RAM = 1;
    table_bank #(.IN_BLOCK_RAM(MAIN_IN_BLOCK_RAM)) u_main
        (clk, wr_en && !wr_shadow, wr_addr, wr_data, rd_en, rd_main, main_q);
    table_bank #(.IN_BLOCK_RAM(1-MAIN_IN_BLOCK_RAM)) u_main_shadow
        (clk, wr_en && wr_shadow, wr_addr, wr_data, rd_en, rd_shadow, shadow_q);
endmodule

module table_bank #(parameter IN_BLOCK_RAM = 1) (
    input wire clk, wr_en,
    input wire [6:0] wr_addr,
    input wire [7:0] wr_data,
    input wire rd_en,
    input wire [6:0] rd_addr,
    output reg [7:0] q
);
    genvar word;
    generate
        if (IN_BLOCK_RAM) begin : embedded
            (* ramstyle = "M9K" *) reg [7:0] mem [0:127];
            always @(posedge clk) begin
                if (wr_en) mem[wr_addr] <= wr_data;
                if (rd_en) q <= mem[rd_addr];
            end
        end else begin : distributed
            reg [7:0] words [0:127];
            for (word=0; word<128; word=word+1) begin : row
                always @(posedge clk)
                    if (wr_en && wr_addr == word) words[word] <= wr_data;
            end
            always @(posedge clk)
                if (rd_en) q <= words[rd_addr];
        end
    endgenerate
endmodule
