module axis_frame_length_formal #(
    parameter integer LANES = 4,
    parameter integer COUNT_BITS = 4
) (
    input wire clk, rst_n, s_valid, s_last, m_ready,
    input wire [LANES-1:0] s_keep,
    output wire s_ready, m_valid, m_overflow,
    output wire [COUNT_BITS-1:0] m_length
);
    axis_frame_length #(.LANES(LANES),.COUNT_BITS(COUNT_BITS)) dut(.*);

    localparam integer LIMIT = (1 << COUNT_BITS) - 1;
    reg started=0, reference_valid;
    reg [COUNT_BITS:0] reference_partial, reference_result;
    wire reference_ready = rst_n && (!reference_valid || m_ready);
    wire [31:0] mathematical_sum = reference_partial + $countones(s_keep);
    wire [COUNT_BITS:0] reference_next = mathematical_sum > LIMIT ?
                                        (COUNT_BITS+1)'(LIMIT+1) : (COUNT_BITS+1)'(mathematical_sum);

    always @(posedge clk) begin
        started <= 1;
        if (!rst_n) begin
            reference_valid <= 0;
            reference_partial <= 0;
            reference_result <= 0;
        end else begin
            if (reference_valid && m_ready) reference_valid <= 0;
            if (reference_ready && s_valid) begin
                if (!s_last) reference_partial <= reference_next;
                else begin
                    reference_valid <= 1;
                    reference_partial <= 0;
                    reference_result <= reference_next;
                end
            end
        end
    end

    always @* begin
        if (!started) assume (!rst_n);
        if (started) begin
            correct_ready: assert (s_ready == reference_ready);
            correct_valid: assert (m_valid == reference_valid);
            if (reference_valid) begin
                correct_length: assert (m_length == (reference_result > LIMIT ? COUNT_BITS'(LIMIT) : reference_result[COUNT_BITS-1:0]));
                correct_overflow: assert (m_overflow == (reference_result > LIMIT));
            end
            exact_limit: cover (rst_n && reference_valid && reference_result == LIMIT);
            saturated: cover (rst_n && reference_valid && reference_result == LIMIT+1);
            stalled_result: cover (rst_n && reference_valid && reference_result != 0 && s_valid && !m_ready);
            replace_with_empty: cover (rst_n && reference_valid && m_ready && s_valid && s_last && s_keep == 0);
        end
    end
endmodule
