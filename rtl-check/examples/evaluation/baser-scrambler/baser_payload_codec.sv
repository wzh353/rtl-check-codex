`timescale 1ns/1ps
module baser_payload_codec #(
    parameter int DATA_WIDTH=64,
    parameter bit DESCRAMBLE=0
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  s_valid,
    output logic                  s_ready,
    input  logic [1:0]            s_header,
    input  logic [DATA_WIDTH-1:0] s_payload,
    output logic                  m_valid,
    input  logic                  m_ready,
    output logic [1:0]            m_header,
    output logic [DATA_WIDTH-1:0] m_payload
);
    logic [57:0] history, next_history;
    logic [DATA_WIDTH-1:0] next_payload;
    logic output_valid;

    assign s_ready = rst_n && (!output_valid || m_ready);
    assign m_valid = rst_n && output_valid;

    always @* begin : transform
        logic [57:0] working;
        logic [DATA_WIDTH-1:0] payload;
        working = history;
        payload = '0;
        for (integer bit_index=0; bit_index<DATA_WIDTH; bit_index=bit_index+1) begin
            payload[bit_index] = s_payload[bit_index] ^ working[38] ^ working[57];
            working = {working[56:0],DESCRAMBLE ? s_payload[bit_index] : payload[bit_index]};
        end
        next_history = working;
        next_payload = payload;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            history <= '1;
            output_valid <= 0;
            m_header <= 0;
            m_payload <= 0;
        end else begin
            if (s_ready) begin
                output_valid <= s_valid;
                if (s_valid) begin
                    history <= next_history;
                    m_header <= s_header;
                    m_payload <= next_payload;
                end
            end
        end
    end
endmodule
