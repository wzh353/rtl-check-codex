module axis_frame_length #(
    parameter integer LANES = 4,
    parameter integer COUNT_BITS = 4
) (
    input wire clk, rst_n,
    input wire s_valid,
    output wire s_ready,
    input wire [LANES-1:0] s_keep,
    input wire s_last,
    output reg m_valid,
    input wire m_ready,
    output reg [COUNT_BITS-1:0] m_length,
    output reg m_overflow
);
    localparam integer LANE_BITS = $clog2(LANES+1);
    localparam integer SUM_BITS = 1 + (LANE_BITS > COUNT_BITS ? LANE_BITS : COUNT_BITS);
    localparam [COUNT_BITS-1:0] MAX_LENGTH = {COUNT_BITS{1'b1}};

    reg [COUNT_BITS-1:0] frame_length;
    reg frame_overflow;
    reg [SUM_BITS-1:0] beat_bytes;
    always_comb begin
        beat_bytes = 0;
        for (integer lane=0; lane<LANES; lane=lane+1)
            beat_bytes = beat_bytes + SUM_BITS'(s_keep[lane]);
    end

    assign s_ready = rst_n && (!m_valid || m_ready);
    wire [SUM_BITS-1:0] total = SUM_BITS'(frame_length) + beat_bytes;
    wire exceeds_limit = frame_overflow || total > SUM_BITS'(MAX_LENGTH);
    wire [COUNT_BITS-1:0] accepted_length = exceeds_limit ? MAX_LENGTH : total[COUNT_BITS-1:0];

    always @(posedge clk) begin
        if (!rst_n) begin
            frame_length <= 0;
            frame_overflow <= 0;
            m_valid <= 0;
            m_length <= 0;
            m_overflow <= 0;
        end else begin
            if (m_ready) m_valid <= 0;
            if (s_valid && s_ready) begin
                if (s_last) begin
                    m_valid <= 1;
                    m_length <= accepted_length;
                    m_overflow <= exceeds_limit;
                    frame_length <= 0;
                    frame_overflow <= 0;
                end else begin
                    frame_length <= accepted_length;
                    frame_overflow <= exceeds_limit;
                end
            end
        end
    end
endmodule
