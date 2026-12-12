module byte_bank (
    input wire clk, rd_en,
    input wire [7:0] wr_addr, rd_addr,
    input wire [15:0] wr_data,
    input wire [1:0] wr_mask,
    output wire [15:0] rd_data
);
    reg [7:0] low_bytes [0:255] /* synthesis syn_ramstyle = "block_ram" */;
    reg [7:0] high_bytes [0:255] /* synthesis syn_ramstyle = "block_ram" */;
    reg [7:0] low_read, high_read;

    always @(posedge clk) begin
        if (wr_mask[0]) low_bytes[wr_addr] <= wr_data[7:0];
        if (rd_en) low_read <= low_bytes[rd_addr];
    end

    always @(posedge clk) begin
        if (wr_mask[1]) high_bytes[wr_addr] <= wr_data[15:8];
        if (rd_en) high_read <= high_bytes[rd_addr];
    end

    assign rd_data = {high_read, low_read};
endmodule
