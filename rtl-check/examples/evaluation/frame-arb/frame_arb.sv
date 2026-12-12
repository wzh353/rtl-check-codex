module frame_arb (
    input  wire clk, rst_n,
    input  wire [1:0] s_valid, s_last,
    input  wire [7:0] s0_data, s1_data,
    output wire [1:0] s_ready,
    input  wire m_ready,
    output wire m_valid, m_src, m_last,
    output wire [7:0] m_data
);
    reg locked, owner, prefer;
    wire selected = locked ? owner : (s_valid[prefer] ? prefer : !prefer);
    assign m_src = selected;
    assign m_valid = s_valid[selected];
    assign m_last = s_last[selected];
    assign m_data = selected ? s1_data : s0_data;
    assign s_ready = m_ready ? (selected ? 2'b10 : 2'b01) : 2'b00;

    always @(posedge clk) begin
        if (!rst_n) begin
            locked <= 1'b0;
            owner <= 1'b0;
            prefer <= 1'b0;
        end else if (m_valid) begin
            if (m_ready && m_last) begin
                locked <= 1'b0;
                prefer <= !selected;
            end else begin
                locked <= 1'b1;
                owner <= selected;
            end
        end
    end
endmodule
