module drm_bank #(parameter HARD = 1) (
    input wire clk, wr_en, rd_en,
    input wire [4:0] wr_addr, rd_addr,
    input wire [15:0] wr_data,
    output reg [15:0] rd_data
);
    generate
        if (HARD) begin : block_storage
            reg [15:0] cells [0:31] /* synthesis syn_ramstyle = "block_ram" */;
            always @(posedge clk) begin
                if (wr_en) cells[wr_addr] <= wr_data;
                if (rd_en) rd_data <= cells[rd_addr];
            end
        end else begin : distributed_storage
            reg [15:0] cells [0:31] /* synthesis syn_ramstyle = "lut_ram" */;
            always @(posedge clk) begin
                if (wr_en) cells[wr_addr] <= wr_data;
                if (rd_en) rd_data <= cells[rd_addr];
            end
        end
    endgenerate
endmodule

module drm_lane #(parameter HARD = 1, parameter FORWARD = 0) (
    input wire clk, wr_en, rd_en,
    input wire [4:0] wr_addr, rd_addr,
    input wire [15:0] wr_data,
    output wire [15:0] rd_data
);
    wire [15:0] stored_word;
    drm_bank #(.HARD(HARD)) u_bank(clk, wr_en, rd_en, wr_addr, rd_addr, wr_data, stored_word);
    generate
        if (FORWARD) begin : write_forwarding
            wire collision = wr_en && wr_addr == rd_addr;
            reg bypass_selected;
            reg [15:0] bypass_word;
            always @(posedge clk) begin
                if (rd_en) begin
                    bypass_selected <= collision;
                    if (collision) bypass_word <= wr_data;
                end
            end
            assign rd_data = bypass_selected ? bypass_word : stored_word;
        end else begin : read_first
            assign rd_data = stored_word;
        end
    endgenerate
endmodule

module drm_pair (
    input wire clk, wr_en, rd_en,
    input wire [4:0] wr_addr, rd_addr,
    input wire [15:0] left_in, right_in,
    output wire [15:0] left_out, right_out
);
    drm_lane #(.HARD(1), .FORWARD(0)) preferred(clk, wr_en, rd_en, wr_addr, rd_addr, left_in, left_out);
    drm_lane #(.HARD(0), .FORWARD(1)) auxiliary(clk, wr_en, rd_en, wr_addr, rd_addr, right_in, right_out);
endmodule
