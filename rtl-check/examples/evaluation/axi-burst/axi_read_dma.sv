module axi_read_dma #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 256
) (
    input wire clk, rst_n,
    input wire req_valid,
    output wire req_ready,
    input wire [31:0] req_addr,
    input wire [15:0] req_bytes,
    output wire arvalid,
    input wire arready,
    output wire [31:0] araddr,
    output wire [7:0] arlen,
    output wire [2:0] arsize,
    output wire [1:0] arburst,
    input wire rvalid,
    output wire rready,
    input wire [8*DATA_BYTES-1:0] rdata,
    input wire [1:0] rresp,
    input wire rlast,
    output wire m_valid,
    input wire m_ready,
    output wire [8*DATA_BYTES-1:0] m_data,
    output wire [DATA_BYTES-1:0] m_keep,
    output wire m_last,
    output reg status_valid,
    input wire status_ready,
    output reg [1:0] status_code,
    output reg [1:0] status_resp
);
    localparam integer DATA_BITS = 8 * DATA_BYTES;
    localparam integer BUFFER_BYTES = 2 * DATA_BYTES;
    localparam integer COUNT_BITS = $clog2(BUFFER_BYTES + 1);
    localparam [1:0] STATUS_OK = 2'd0, STATUS_RESPONSE = 2'd1,
                     STATUS_ADDRESS = 2'd2, STATUS_PROTOCOL = 2'd3;
    localparam [6:0] OFFSET_MASK = 7'(DATA_BYTES - 1);

    reg descriptor_active, halted;
    reg [15:0] descriptor_bytes_left;
    reg [1:0] first_error_resp;
    reg [8:0] burst_beats_left;
    reg [12:0] burst_bytes_left;
    reg [6:0] beat_offset;
    reg [2*DATA_BITS-1:0] byte_buffer;
    reg [COUNT_BITS-1:0] buffer_count;

    wire take_request = !descriptor_active && !halted && !status_valid;
    wire plan_req_ready, plan_req_rejected, plan_arvalid;
    wire [12:0] plan_bytes;
    wire may_issue = descriptor_active && burst_beats_left == 0;
    assign req_ready = take_request && plan_req_ready;
    assign arvalid = may_issue && plan_arvalid;

    axi_read_burst_splitter #(
        .DATA_BYTES(DATA_BYTES), .MAX_BURST_BEATS(MAX_BURST_BEATS)
    ) planner (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid && take_request), .req_ready(plan_req_ready),
        .req_rejected(plan_req_rejected), .req_addr(req_addr), .req_bytes(req_bytes),
        .arvalid(plan_arvalid), .arready(may_issue && arready),
        .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .ar_payload_bytes(plan_bytes)
    );

    wire received_all_bytes = descriptor_bytes_left == 0;
    wire [COUNT_BITS-1:0] word_bytes = COUNT_BITS'(DATA_BYTES);
    assign m_valid = rst_n && (buffer_count >= word_bytes ||
                              (received_all_bytes && buffer_count != 0));
    assign m_last = m_valid && received_all_bytes && buffer_count <= word_bytes;
    assign m_data = byte_buffer[DATA_BITS-1:0];
    genvar lane;
    generate
        for (lane = 0; lane < DATA_BYTES; lane = lane + 1) begin : keep_lanes
            assign m_keep[lane] = COUNT_BITS'(lane) < buffer_count;
        end
    endgenerate

    wire [COUNT_BITS-1:0] stream_bytes = buffer_count < word_bytes ? buffer_count : word_bytes;
    wire m_fire = m_valid && m_ready;
    wire [COUNT_BITS-1:0] after_pop = m_fire ? buffer_count - stream_bytes : buffer_count;
    wire [7:0] available_lanes = 8'(DATA_BYTES) - {1'b0, beat_offset};
    wire [7:0] useful_bytes = burst_bytes_left < {5'd0, available_lanes} ?
                              8'(burst_bytes_left) : available_lanes;
    wire [COUNT_BITS:0] after_push = {1'b0, after_pop} + (COUNT_BITS+1)'(useful_bytes);
    wire room_for_beat = after_push <= (COUNT_BITS+1)'(BUFFER_BYTES);
    assign rready = rst_n && descriptor_active && burst_beats_left != 0 && room_for_beat;
    wire r_fire = rvalid && rready;
    wire r_store = r_fire && (rlast === (burst_beats_left == 1));
    wire response_okay = rresp === 2'b00;
    wire [DATA_BITS-1:0] shifted_data = rdata >> (8 * beat_offset);

    reg [2*DATA_BITS-1:0] buffer_next;
    always @* begin
        buffer_next = m_fire ? byte_buffer >> DATA_BITS : byte_buffer;
        if (r_store) begin
            for (integer byte_index = 0; byte_index < DATA_BYTES; byte_index = byte_index + 1) begin
                if (byte_index < useful_bytes)
                    buffer_next[8*(int'(after_pop)+byte_index) +: 8] =
                        response_okay ? shifted_data[8*byte_index +: 8] : 8'd0;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            descriptor_active <= 0;
            halted <= 0;
            descriptor_bytes_left <= 0;
            first_error_resp <= 0;
            burst_beats_left <= 0;
            burst_bytes_left <= 0;
            beat_offset <= 0;
            byte_buffer <= 0;
            buffer_count <= 0;
            status_valid <= 0;
            status_code <= STATUS_OK;
            status_resp <= 0;
        end else begin
            if (m_fire || r_store) begin
                byte_buffer <= buffer_next;
                buffer_count <= r_store ? COUNT_BITS'(after_push) : after_pop;
            end
            if (status_valid && status_ready)
                status_valid <= 0;
            if (req_valid && req_ready) begin
                first_error_resp <= 0;
                descriptor_bytes_left <= req_bytes;
                if (plan_req_rejected || req_bytes == 0) begin
                    status_valid <= 1;
                    status_code <= plan_req_rejected ? STATUS_ADDRESS : STATUS_OK;
                    status_resp <= 0;
                end else begin
                    descriptor_active <= 1;
                end
            end
            if (arvalid && arready) begin
                burst_beats_left <= {1'b0, arlen} + 9'd1;
                burst_bytes_left <= plan_bytes;
                beat_offset <= araddr[6:0] & OFFSET_MASK;
            end
            if (r_fire) begin
                if (r_store) begin
                    burst_beats_left <= burst_beats_left - 9'd1;
                    burst_bytes_left <= burst_bytes_left - {5'd0, useful_bytes};
                    descriptor_bytes_left <= descriptor_bytes_left - {8'd0, useful_bytes};
                    beat_offset <= 0;
                    if (!response_okay && first_error_resp === 2'b00)
                        first_error_resp <= rresp;
                end else begin
                    halted <= 1;
                    descriptor_active <= 0;
                    status_valid <= 1;
                    status_code <= STATUS_PROTOCOL;
                    status_resp <= 0;
                end
            end
            if (m_fire && m_last) begin
                descriptor_active <= 0;
                status_valid <= 1;
                status_code <= first_error_resp === 2'b00 ? STATUS_OK : STATUS_RESPONSE;
                status_resp <= first_error_resp;
            end
        end
    end
endmodule
