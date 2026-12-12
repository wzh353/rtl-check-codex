`timescale 1ns/1ps
module baser_block_decoder (
    input  logic        clk, rst_n,
    input  logic        s_valid,
    output logic        s_ready,
    input  logic [1:0]  s_header,
    input  logic [63:0] s_payload,
    input  logic        m_ready,
    output logic        m_valid,
    output logic [63:0] m_rxd,
    output logic [7:0]  m_rxc,
    output logic        m_bad_block,
    output logic [2:0]  m_error
);
    localparam [2:0] GOOD=0, BAD_HEADER=1, BAD_TYPE=2, BAD_PADDING=3, BAD_CONTROL=4, BAD_ORDERED=5;
    localparam [63:0] ERROR_WORD={8{8'hfe}};
    localparam [63:0] START4_PADDING=64'h000000f000000000;
    logic full;
    logic [63:0] decoded_data;
    logic [7:0] decoded_ctrl;
    logic [2:0] decoded_error;

    assign s_ready=rst_n && (!full || m_ready);
    assign m_valid=rst_n && full;
    assign m_bad_block=m_valid && (m_error!=GOOD);

    function automatic [8:0] control_symbol(input logic [6:0] code);
        case (code)
            7'h00: control_symbol={1'b1,8'h07};
            7'h06: control_symbol={1'b1,8'h06};
            7'h1e: control_symbol={1'b1,8'hfe};
            7'h2d: control_symbol={1'b1,8'h1c};
            7'h33: control_symbol={1'b1,8'h3c};
            7'h4b: control_symbol={1'b1,8'h7c};
            7'h55: control_symbol={1'b1,8'hbc};
            7'h66: control_symbol={1'b1,8'hdc};
            7'h78: control_symbol={1'b1,8'hf7};
            default: control_symbol={1'b0,8'hfe};
        endcase
    endfunction

    always @* begin : decode_block
        logic [7:0] data_lanes,start_lanes,term_lanes,ordered_lanes;
        logic [63:0] padding,data_fields;
        logic known_type,bad_control,bad_ordered;
        logic [8:0] symbol;
        logic [3:0] ordered_code;

        data_lanes=0;
        start_lanes=0;
        term_lanes=0;
        ordered_lanes=0;
        padding=0;
        known_type=1;
        case (s_payload[7:0])
            8'h1e: begin end
            8'h2d: begin ordered_lanes=8'h10; data_lanes=8'he0; end
            8'h33: begin start_lanes=8'h10; data_lanes=8'he0; padding=START4_PADDING; end
            8'h4b: begin ordered_lanes=8'h01; data_lanes=8'h0e; end
            8'h55: begin ordered_lanes=8'h11; data_lanes=8'hee; end
            8'h66: begin ordered_lanes=8'h01; start_lanes=8'h10; data_lanes=8'hee; padding=START4_PADDING; end
            8'h78: begin start_lanes=8'h01; data_lanes=8'hfe; end
            8'h87: term_lanes=8'h01;
            8'h99: term_lanes=8'h02;
            8'haa: term_lanes=8'h04;
            8'hb4: term_lanes=8'h08;
            8'hcc: term_lanes=8'h10;
            8'hd2: term_lanes=8'h20;
            8'he1: term_lanes=8'h40;
            8'hff: term_lanes=8'h80;
            default: known_type=0;
        endcase

        if (term_lanes!=0)
            data_lanes=term_lanes-8'd1;
        for (integer lane=0; lane<7; lane=lane+1)
            if (term_lanes[lane])
                padding=(64'h7f >> lane) << (8+8*lane);

        data_fields=term_lanes!=0 ? {8'b0,s_payload[63:8]} : s_payload;
        decoded_data=0;
        decoded_ctrl=~data_lanes;
        bad_control=0;
        bad_ordered=0;
        symbol=0;
        ordered_code=0;
        for (integer lane=0; lane<8; lane=lane+1) begin
            if (data_lanes[lane]) begin
                decoded_data[8*lane+:8]=data_fields[8*lane+:8];
            end else if (start_lanes[lane]) begin
                decoded_data[8*lane+:8]=8'hfb;
            end else if (term_lanes[lane]) begin
                decoded_data[8*lane+:8]=8'hfd;
            end else if (ordered_lanes[lane]) begin
                ordered_code=lane==0 ? s_payload[35:32] : s_payload[39:36];
                case (ordered_code)
                    4'h0: decoded_data[8*lane+:8]=8'h9c;
                    4'hf: decoded_data[8*lane+:8]=8'h5c;
                    default: bad_ordered=1;
                endcase
            end else begin
                symbol=control_symbol(s_payload[8+7*lane+:7]);
                decoded_data[8*lane+:8]=symbol[7:0];
                bad_control=bad_control || !symbol[8];
            end
        end

        decoded_error=GOOD;
        case (s_header)
            2'b10: begin decoded_data=s_payload; decoded_ctrl=0; end
            2'b01: begin
                if (!known_type) decoded_error=BAD_TYPE;
                else if ((s_payload & padding) !== 64'b0) decoded_error=BAD_PADDING;
                else if (bad_control) decoded_error=BAD_CONTROL;
                else if (bad_ordered) decoded_error=BAD_ORDERED;
            end
            default: decoded_error=BAD_HEADER;
        endcase
        if (decoded_error!=GOOD) begin
            decoded_data=ERROR_WORD;
            decoded_ctrl=8'hff;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            full<=0;
            m_rxd<=0;
            m_rxc<=0;
            m_error<=GOOD;
        end else if (s_ready) begin
            full<=s_valid;
            if (s_valid) begin
                m_rxd<=decoded_data;
                m_rxc<=decoded_ctrl;
                m_error<=decoded_error;
            end
        end
    end
endmodule
