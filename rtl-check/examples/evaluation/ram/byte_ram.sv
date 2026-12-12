module byte_ram #(
    parameter integer DEPTH = 4,
    parameter integer BYTE_LANES = 1,
    parameter integer WRITE_FIRST = 0,
    localparam integer ADDR_WIDTH = DEPTH > 1 ? $clog2(DEPTH) : 1
) (
    input  logic                      clk,
    input  logic                      rst_n,
    input  logic                      wr_en,
    input  logic [ADDR_WIDTH-1:0]     wr_addr,
    input  logic [BYTE_LANES-1:0]     wr_mask,
    input  logic [8*BYTE_LANES-1:0]   wr_data,
    input  logic                      rd_en,
    input  logic [ADDR_WIDTH-1:0]     rd_addr,
    output logic                      rd_valid,
    output logic [8*BYTE_LANES-1:0]   rd_data
);
    logic [8*BYTE_LANES-1:0] memory [0:DEPTH-1];
    wire [ADDR_WIDTH-1:0] write_index = wr_addr;
    wire write_valid = wr_en && int'(wr_addr) < DEPTH;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rd_valid <= 1'b0;
            rd_data <= '0;
        end else begin
            rd_valid <= 1'b0;
            if (write_valid) begin
                for (integer lane = 0; lane < BYTE_LANES; lane = lane + 1)
                    if (wr_mask[lane]) memory[write_index][8*lane +: 8] <= wr_data[8*lane +: 8];
            end
            if (rd_en && int'(rd_addr) < DEPTH) begin
                rd_valid <= 1'b1;
                rd_data <= memory[rd_addr];
                if (WRITE_FIRST != 0 && write_valid && wr_addr == rd_addr) begin
                    for (integer lane = 0; lane < BYTE_LANES; lane = lane + 1)
                        if (wr_mask[lane]) rd_data[8*lane +: 8] <= wr_data[8*lane +: 8];
                end
            end
        end
    end
endmodule
