module axis_frame_cdc #(
    parameter integer DATA_WIDTH = 8,
    parameter integer ADDR_WIDTH = 2
) (
    input wire s_clk, s_rst_n,
    input wire s_valid,
    output wire s_ready,
    input wire [DATA_WIDTH-1:0] s_data,
    input wire s_last, s_bad,
    input wire m_clk, m_rst_n,
    output wire m_valid,
    input wire m_ready,
    output wire [DATA_WIDTH-1:0] m_data,
    output wire m_last
);
    localparam integer DEPTH = 1 << ADDR_WIDTH;
    localparam integer PTR_WIDTH = ADDR_WIDTH + 1;
    localparam [PTR_WIDTH-1:0] WRAP = PTR_WIDTH'(DEPTH);
    localparam [PTR_WIDTH-1:0] FULL_MASK = WRAP | (WRAP >> 1);

    reg [DATA_WIDTH:0] memory [0:DEPTH-1];
    reg [PTR_WIDTH-1:0] write_ptr, published_end;
    reg dropping_frame, commit_toggle;
    reg [PTR_WIDTH-1:0] read_ptr, read_gray, visible_end;
    reg commit_ack;
    (* async_reg = "true" *) reg [PTR_WIDTH-1:0] read_meta, read_sync;
    (* async_reg = "true" *) reg ack_meta, ack_sync;
    (* async_reg = "true" *) reg commit_meta, commit_sync;

    wire [PTR_WIDTH-1:0] write_next = write_ptr + 1'b1;
    wire [PTR_WIDTH-1:0] read_next = read_ptr + 1'b1;
    wire full = ((write_ptr >> 1) ^ write_ptr) == (read_sync ^ FULL_MASK);
    assign s_ready = s_rst_n && (dropping_frame || (!full && commit_toggle == ack_sync));
    wire input_fire = s_valid && s_ready;
    assign m_valid = m_rst_n && (read_ptr != visible_end);
    assign {m_last, m_data} = memory[read_ptr[ADDR_WIDTH-1:0]];

    always @(posedge s_clk) begin
        if (input_fire && !dropping_frame)
            memory[write_ptr[ADDR_WIDTH-1:0]] <= {s_last, s_data};
    end

    always @(posedge s_clk or negedge s_rst_n) begin
        if (!s_rst_n) begin
            write_ptr <= 0;
            published_end <= 0;
            dropping_frame <= 0;
            commit_toggle <= 0;
            read_meta <= 0;
            read_sync <= 0;
            ack_meta <= 0;
            ack_sync <= 0;
        end else begin
            read_meta <= read_gray;
            read_sync <= read_meta;
            ack_meta <= commit_ack;
            ack_sync <= ack_meta;
            if (input_fire) begin
                if (dropping_frame) begin
                    if (s_last) dropping_frame <= 0;
                end else if (s_last) begin
                    if (s_bad) begin
                        write_ptr <= published_end;
                    end else begin
                        write_ptr <= write_next;
                        published_end <= write_next;
                        commit_toggle <= !commit_toggle;
                    end
                end else if (write_next == (published_end ^ WRAP)) begin
                    write_ptr <= published_end;
                    dropping_frame <= 1;
                end else begin
                    write_ptr <= write_next;
                end
            end
        end
    end

    always @(posedge m_clk or negedge m_rst_n) begin
        if (!m_rst_n) begin
            read_ptr <= 0;
            read_gray <= 0;
            visible_end <= 0;
            commit_meta <= 0;
            commit_sync <= 0;
            commit_ack <= 0;
        end else begin
            commit_meta <= commit_toggle;
            commit_sync <= commit_meta;
            if (commit_sync != commit_ack) begin
                visible_end <= published_end;
                commit_ack <= commit_sync;
            end
            if (m_valid && m_ready) begin
                read_ptr <= read_next;
                read_gray <= (read_next >> 1) ^ read_next;
            end
        end
    end
endmodule
