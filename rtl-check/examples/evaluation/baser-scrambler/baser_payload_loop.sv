`timescale 1ns/1ps
module baser_payload_loop #(
    parameter int DATA_WIDTH=64
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  s_valid,
    output wire                  s_ready,
    input  wire [1:0]            s_header,
    input  wire [DATA_WIDTH-1:0] s_payload,
    input  wire [DATA_WIDTH-1:0] error_mask,
    output wire                  link_valid,
    output wire                  link_ready,
    output wire [1:0]            link_header,
    output wire [DATA_WIDTH-1:0] link_payload,
    output wire [DATA_WIDTH-1:0] wire_payload,
    output wire                  m_valid,
    input  wire                  m_ready,
    output wire [1:0]            m_header,
    output wire [DATA_WIDTH-1:0] m_payload
);
    assign wire_payload = link_payload ^ error_mask;

    baser_payload_codec #(.DATA_WIDTH(DATA_WIDTH)) tx(
        .clk(clk),.rst_n(rst_n),.s_valid(s_valid),.s_ready(s_ready),.s_header(s_header),.s_payload(s_payload),
        .m_valid(link_valid),.m_ready(link_ready),.m_header(link_header),.m_payload(link_payload));
    baser_payload_codec #(.DATA_WIDTH(DATA_WIDTH),.DESCRAMBLE(1)) rx(
        .clk(clk),.rst_n(rst_n),.s_valid(link_valid),.s_ready(link_ready),.s_header(link_header),.s_payload(wire_payload),
        .m_valid(m_valid),.m_ready(m_ready),.m_header(m_header),.m_payload(m_payload));
endmodule
