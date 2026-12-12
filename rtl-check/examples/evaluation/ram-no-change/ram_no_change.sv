module ram_no_change (
    input  logic        clk, rst_n,
    input  logic        wr_en,
    input  logic [1:0]  wr_addr, wr_mask,
    input  logic [15:0] wr_data,
    input  logic        rd_en,
    input  logic [1:0]  rd_addr,
    output wire         rsp_valid,
    output wire [15:0]  rsp_data
);
    logic [15:0] memory [0:3];
    logic [15:0] read_output;
    logic [15:0] data_pipe [0:2];
    logic [2:0] valid_pipe;
    wire collision = wr_en && (|wr_mask) && wr_addr == rd_addr;

    assign rsp_valid = valid_pipe[2];
    assign rsp_data = data_pipe[2];

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            read_output <= 16'h5aa5;
            valid_pipe <= '0;
            data_pipe[0] <= '0;
            data_pipe[1] <= '0;
            data_pipe[2] <= '0;
        end else begin
            if (wr_en) begin
                if (wr_mask[0]) memory[wr_addr][7:0] <= wr_data[7:0];
                if (wr_mask[1]) memory[wr_addr][15:8] <= wr_data[15:8];
            end
            valid_pipe <= {valid_pipe[1:0],rd_en};
            data_pipe[2] <= data_pipe[1];
            data_pipe[1] <= data_pipe[0];
            if (rd_en) begin
                if (collision) begin
                    data_pipe[0] <= read_output;
                end else begin
                    read_output <= memory[rd_addr];
                    data_pipe[0] <= memory[rd_addr];
                end
            end
        end
    end
endmodule
