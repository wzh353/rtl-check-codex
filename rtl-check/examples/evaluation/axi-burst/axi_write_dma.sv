module axi_write_dma #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 256
) (
    input wire clk, rst_n,
    input wire req_valid,
    output wire req_ready,
    input wire [31:0] req_addr,
    input wire [15:0] req_bytes,
    input wire s_valid,
    output wire s_ready,
    input wire [8*DATA_BYTES-1:0] s_data,
    input wire [DATA_BYTES-1:0] s_keep,
    output wire awvalid,
    input wire awready,
    output reg [31:0] awaddr,
    output reg [7:0] awlen,
    output wire [2:0] awsize,
    output wire [1:0] awburst,
    output reg wvalid,
    input wire wready,
    output reg [8*DATA_BYTES-1:0] wdata,
    output reg [DATA_BYTES-1:0] wstrb,
    output reg wlast,
    input wire bvalid,
    output wire bready,
    input wire [1:0] bresp,
    output reg status_valid,
    input wire status_ready,
    output reg [1:0] status_code, status_resp
);
    localparam integer DATA_BITS = 8 * DATA_BYTES;
    localparam integer CAPACITY = 2 * DATA_BYTES;
    localparam integer COUNT_BITS = $clog2(CAPACITY + 1);
    localparam [6:0] OFFSET_MASK = 7'(DATA_BYTES - 1);

    reg descriptor_active, burst_active, aw_pending;
    reg [15:0] source_left, write_left;
    reg [12:0] burst_bytes_left;
    reg [8:0] beats_left;
    reg [6:0] beat_offset;
    reg [1:0] first_error;
    reg [2*DATA_BITS-1:0] byte_buffer;
    reg [CAPACITY-1:0] keep_buffer;
    reg [COUNT_BITS-1:0] buffered;

    wire idle = !descriptor_active && !status_valid;
    wire plan_req_ready, plan_req_rejected, plan_valid;
    wire [31:0] plan_addr;
    wire [7:0] plan_len;
    wire [12:0] plan_bytes;
    wire plan_ready = descriptor_active && !burst_active;

    axi_read_burst_splitter #(.DATA_BYTES(DATA_BYTES), .MAX_BURST_BEATS(MAX_BURST_BEATS)) planner (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid && idle), .req_ready(plan_req_ready), .req_rejected(plan_req_rejected),
        .req_addr(req_addr), .req_bytes(req_bytes),
        .arvalid(plan_valid), .arready(plan_ready), .araddr(plan_addr), .arlen(plan_len),
        .arsize(awsize), .arburst(awburst), .ar_payload_bytes(plan_bytes)
    );

    assign req_ready = idle && plan_req_ready;
    assign awvalid = rst_n && burst_active && aw_pending;
    reg [7:0] write_bytes;
    assign bready = rst_n && burst_active && !aw_pending && beats_left == 0;

    wire w_fire = wvalid && wready;
    wire b_fire = bvalid && bready;
    wire [COUNT_BITS-1:0] after_pop = w_fire ? buffered - COUNT_BITS'(write_bytes) : buffered;
    wire [7:0] input_bytes = source_left < 16'(DATA_BYTES) ? 8'(source_left) : 8'(DATA_BYTES);
    wire [COUNT_BITS:0] after_push = {1'b0, after_pop} + (COUNT_BITS+1)'(input_bytes);
    assign s_ready = rst_n && descriptor_active && source_left != 0 && after_push <= (COUNT_BITS+1)'(CAPACITY);
    wire s_fire = s_valid && s_ready;

    always_comb begin : write_beat
        reg [7:0] lanes_left;
        reg [DATA_BITS-1:0] lane_data;
        reg [DATA_BYTES-1:0] lane_keep;
        lanes_left = 8'(DATA_BYTES) - {1'b0, beat_offset};
        write_bytes = burst_bytes_left < {5'd0, lanes_left} ? 8'(burst_bytes_left) : lanes_left;
        wvalid = rst_n && burst_active && beats_left != 0 && buffered >= COUNT_BITS'(write_bytes);
        wlast = wvalid && beats_left == 9'd1;
        lane_data = '0;
        lane_keep = '0;
        for (integer lane = 0; lane < DATA_BYTES; lane = lane + 1) begin
            if (lane >= int'(beat_offset) && lane - int'(beat_offset) < int'(write_bytes)) begin
                lane_data[8*lane +: 8] = byte_buffer[8*(lane-int'(beat_offset)) +: 8];
                lane_keep[lane] = keep_buffer[lane-int'(beat_offset)];
            end
        end
        wdata = lane_data;
        wstrb = lane_keep;
    end

    reg [2*DATA_BITS-1:0] next_bytes;
    reg [CAPACITY-1:0] next_keep;
    always_comb begin
        next_bytes = w_fire ? byte_buffer >> (8*write_bytes) : byte_buffer;
        next_keep = w_fire ? keep_buffer >> write_bytes : keep_buffer;
        if (s_fire) begin
            for (integer byte_index = 0; byte_index < DATA_BYTES; byte_index = byte_index + 1) begin
                if (byte_index < int'(input_bytes)) begin
                    next_bytes[8*(int'(after_pop)+byte_index) +: 8] = s_data[8*byte_index +: 8];
                    next_keep[int'(after_pop)+byte_index] = s_keep[byte_index];
                end
            end
        end
    end

    wire [1:0] response = first_error === 2'b00 ? bresp : first_error;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            descriptor_active <= 0;
            burst_active <= 0;
            aw_pending <= 0;
            source_left <= 0;
            write_left <= 0;
            burst_bytes_left <= 0;
            beats_left <= 0;
            beat_offset <= 0;
            first_error <= 0;
            awaddr <= 0;
            awlen <= 0;
            byte_buffer <= 0;
            keep_buffer <= 0;
            buffered <= 0;
            status_valid <= 0;
            status_code <= 0;
            status_resp <= 0;
        end else begin
            if (s_fire || w_fire) begin
                byte_buffer <= next_bytes;
                keep_buffer <= next_keep;
                buffered <= s_fire ? COUNT_BITS'(after_push) : after_pop;
            end
            if (s_fire) source_left <= source_left - {8'd0, input_bytes};
            if (status_valid && status_ready) status_valid <= 0;

            if (req_valid && req_ready) begin
                first_error <= 0;
                if (req_bytes == 0 || plan_req_rejected) begin
                    status_valid <= 1;
                    status_code <= plan_req_rejected ? 2'd2 : 2'd0;
                    status_resp <= 0;
                end else begin
                    descriptor_active <= 1;
                    source_left <= req_bytes;
                    write_left <= req_bytes;
                end
            end
            if (plan_valid && plan_ready) begin
                burst_active <= 1;
                aw_pending <= 1;
                awaddr <= plan_addr;
                awlen <= plan_len;
                beat_offset <= plan_addr[6:0] & OFFSET_MASK;
                beats_left <= {1'b0, plan_len} + 9'd1;
                burst_bytes_left <= plan_bytes;
            end
            if (awvalid && awready) aw_pending <= 0;
            if (w_fire) begin
                write_left <= write_left - {8'd0, write_bytes};
                burst_bytes_left <= burst_bytes_left - {5'd0, write_bytes};
                beats_left <= beats_left - 9'd1;
                beat_offset <= 0;
            end
            if (b_fire) begin
                first_error <= response;
                burst_active <= 0;
                if (write_left == 0) begin
                    descriptor_active <= 0;
                    status_valid <= 1;
                    status_code <= response === 2'b00 ? 2'd0 : 2'd1;
                    status_resp <= response;
                end
            end
        end
    end
endmodule
