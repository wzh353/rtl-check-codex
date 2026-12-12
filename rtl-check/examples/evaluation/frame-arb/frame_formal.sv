module frame_formal (
    input wire clk, rst_n, m_ready,
    input wire [1:0] s_valid, s_last,
    input wire [7:0] s0_data, s1_data,
    output wire [1:0] s_ready,
    output wire m_valid, m_src, m_last,
    output wire [7:0] m_data
);
    frame_arb dut(.*);
    wire fire = m_valid && m_ready;
    reg seen=0, in_frame, frame_src, next_priority;
    reg pending, pending_src;
    reg [8:0] pending_word;
    reg [1:0] stalled_input, previous_last;
    reg [7:0] previous_a, previous_b;
    reg previous_gap, two_gaps, tail_blocked, blocked_src, tail_delivered, completed_src;
    wire gap = in_frame && !s_valid[frame_src] && s_valid[!frame_src] && !m_valid;

    always @(posedge clk) begin
        seen <= 1'b1;
        stalled_input <= rst_n ? (s_valid & ~s_ready) : 2'b00;
        previous_last <= s_last;
        previous_a <= s0_data;
        previous_b <= s1_data;
        pending <= rst_n && m_valid && !m_ready;
        pending_src <= m_src;
        pending_word <= {m_last,m_data};
        previous_gap <= rst_n && gap;
        two_gaps <= rst_n && gap && previous_gap;
        tail_blocked <= rst_n && in_frame && m_src==frame_src && m_valid && m_last && !m_ready && s_valid==2'b11;
        blocked_src <= m_src;
        tail_delivered <= rst_n && tail_blocked && fire && m_last && m_src==blocked_src && s_valid==2'b11;
        completed_src <= m_src;
        if (!rst_n) begin
            in_frame <= 1'b0;
            next_priority <= 1'b0;
        end else if (fire) begin
            in_frame <= !m_last;
            frame_src <= m_src;
            if (m_last) next_priority <= !m_src;
        end
    end

    always @* begin
        if (!seen) assume (!rst_n);
        if (seen && rst_n) begin
            if (stalled_input[0]) assume (s_valid[0] && {s_last[0],s0_data}=={previous_last[0],previous_a});
            if (stalled_input[1]) assume (s_valid[1] && {s_last[1],s1_data}=={previous_last[1],previous_b});
            accepted_input: assert ((s_ready & s_valid)==(fire ? (m_src ? 2'b10 : 2'b01) : 2'b00));
            if (m_valid) routed_word: assert (s_valid[m_src] && m_last==s_last[m_src] && m_data==(m_src ? s1_data : s0_data));
            if (pending) same_offer: assert (m_valid && m_src==pending_src && {m_last,m_data}==pending_word);
            if (in_frame) same_packet: assert (m_valid==s_valid[frame_src] && (!m_valid || m_src==frame_src));
            if (!in_frame && !pending) begin
                available: assert (m_valid==(|s_valid));
                if (s_valid==2'b11) next_packet_priority: assert (m_src==next_priority);
            end
            if (two_gaps && in_frame) returns_after_gap: cover (s_valid==2'b11 && fire && m_last && m_src==frame_src);
            if (tail_delivered) next_after_stalled_last: cover (s_valid==2'b11 && fire && m_src!=completed_src);
        end
    end
endmodule
