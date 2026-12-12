module axis_narrow (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        s_valid,
    output wire        s_ready,
    input  wire [15:0] s_data,
    input  wire [1:0]  s_keep,
    input  wire        s_last,
    output wire        m_valid,
    input  wire        m_ready,
    output wire [7:0]  m_data,
    output wire        m_keep,
    output wire        m_last
);
    reg [15:0] data;
    reg [1:0] pending;
    reg frame_end;

    assign m_keep = |pending;
    assign m_valid = m_keep || frame_end;
    assign s_ready = !m_valid;
    assign m_data = pending[0] ? data[7:0] : data[15:8];
    assign m_last = frame_end && (pending != 2'b11);

    always @(posedge clk) begin
        if (!rst_n) begin
            data <= 16'b0;
            pending <= 2'b00;
            frame_end <= 1'b0;
        end else if (s_valid && s_ready) begin
            data <= s_data;
            pending <= s_keep;
            frame_end <= s_last;
        end else if (m_valid && m_ready) begin
            if (pending == 2'b11) begin
                pending <= 2'b10;
            end else begin
                pending <= 2'b00;
                frame_end <= 1'b0;
            end
        end
    end
endmodule
