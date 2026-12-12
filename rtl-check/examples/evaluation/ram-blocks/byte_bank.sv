module byte_bank (
    input wire clk, rd_en,
    input wire [7:0] wr_addr, rd_addr,
    input wire [15:0] wr_data,
    input wire [1:0] wr_mask,
    output reg [15:0] rd_data
);
    (* ramstyle = "M9K" *) reg [1:0][7:0] mem [0:255];
    always @(posedge clk) begin
        if (wr_mask[0]) mem[wr_addr][0] <= wr_data[7:0];
        if (wr_mask[1]) mem[wr_addr][1] <= wr_data[15:8];
        if (rd_en) rd_data <= mem[rd_addr];
    end
endmodule
