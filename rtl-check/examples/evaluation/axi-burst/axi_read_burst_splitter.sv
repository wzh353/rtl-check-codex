module axi_read_burst_splitter #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 256
) (
    input wire clk, rst_n,
    input wire req_valid,
    output wire req_ready, req_rejected,
    input wire [31:0] req_addr,
    input wire [15:0] req_bytes,
    output wire arvalid,
    input wire arready,
    output wire [31:0] araddr,
    output wire [7:0] arlen,
    output wire [2:0] arsize,
    output wire [1:0] arburst,
    output wire [12:0] ar_payload_bytes
);
    localparam integer BEAT_SHIFT = $clog2(DATA_BYTES);
    localparam [15:0] BEAT_MASK = 16'(DATA_BYTES - 1);
    localparam [15:0] BURST_BYTES = 16'(MAX_BURST_BEATS * DATA_BYTES);

    generate
        if (DATA_BYTES < 1 || DATA_BYTES > 128 || (DATA_BYTES & (DATA_BYTES - 1)) != 0 ||
            MAX_BURST_BEATS < 1 || MAX_BURST_BEATS > 256) begin : invalid_configuration
            initial $fatal(1, "DATA_BYTES must be a power of two from 1 to 128. MAX_BURST_BEATS must be 1 to 256.");
        end
    endgenerate

    reg [31:0] next_addr;
    reg [15:0] bytes_left;

    wire [32:0] request_last = {1'b0, req_addr} + {17'd0, req_bytes} - 33'd1;
    wire [15:0] offset = next_addr[15:0] & BEAT_MASK;
    wire [15:0] page_room = 16'd4096 - {4'b0, next_addr[11:0]};
    wire [15:0] burst_room = BURST_BYTES - offset;
    wire [15:0] page_payload = bytes_left < page_room ? bytes_left : page_room;
    wire [15:0] payload = page_payload < burst_room ? page_payload : burst_room;
    wire [8:0] beats = 9'((payload + offset + BEAT_MASK) >> BEAT_SHIFT);

    assign req_ready = rst_n && bytes_left == 0;
    assign req_rejected = req_valid && req_ready && req_bytes != 0 && request_last[32];
    assign arvalid = rst_n && bytes_left != 0;
    assign araddr = next_addr;
    assign arlen = 8'(beats - 9'd1);
    assign arsize = 3'(BEAT_SHIFT);
    assign arburst = 2'b01;
    assign ar_payload_bytes = 13'(payload);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_addr <= 0;
            bytes_left <= 0;
        end else if (req_valid && req_ready && !req_rejected) begin
            next_addr <= req_addr;
            bytes_left <= req_bytes;
        end else if (arvalid && arready) begin
            next_addr <= next_addr + {16'd0, payload};
            bytes_left <= bytes_left - payload;
        end
    end
endmodule
