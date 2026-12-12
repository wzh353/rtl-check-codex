`timescale 1ns/1ps
module xgmii_frame_check64 #(
    parameter int MIN_BODY=60,
    parameter int MAX_BODY=1518
) (
    input  logic        clk,rst_n,
    input  logic        s_valid,
    output logic        s_ready,
    input  logic [63:0] s_rxd,
    input  logic [7:0]  s_rxc,
    input  logic        m_ready,
    output logic        m_valid,m_good,m_terminated,
    output logic [2:0]  m_error,m_start_lane,m_end_lane,
    output logic [15:0] m_length,
    output logic [31:0] m_seen_fcs,m_computed_fcs
);
    localparam [1:0] SEARCH=0,PREAMBLE=1,BODY=2;
    localparam [2:0] GOOD=0,BAD_START=1,BAD_PREAMBLE=2,BAD_SYMBOL=3,BAD_LENGTH=4,BAD_FCS=5;
    localparam [7:0] START_CHAR=8'hfb,TERMINATE_CHAR=8'hfd,IDLE_CHAR=8'h07;

    typedef struct packed {
        logic [1:0] phase;
        logic [2:0] preamble_octets;
        logic [2:0] start_lane;
        logic [2:0] error_code;
        logic [15:0] wire_octets;
        logic [31:0] crc,tail;
    } frame_t;
    typedef struct packed {
        logic terminated;
        logic [2:0] error_code,start_lane,end_lane;
        logic [15:0] length;
        logic [31:0] received,computed;
    } verdict_t;

    frame_t frame,next_frame;
    verdict_t verdict,next_verdict;
    logic queued,finished;

    assign s_ready=rst_n && (!queued || m_ready);
    assign m_valid=rst_n && queued;
    assign m_good=m_valid && verdict.error_code==GOOD;
    assign m_terminated=verdict.terminated;
    assign m_error=verdict.error_code;
    assign m_start_lane=verdict.start_lane;
    assign m_end_lane=verdict.end_lane;
    assign m_length=verdict.length;
    assign m_seen_fcs=verdict.received;
    assign m_computed_fcs=verdict.computed;

    function automatic [31:0] update_crc(input [31:0] state,input [7:0] octet);
        logic [31:0] work;
        work=state;
        for (integer bit_index=0; bit_index<8; bit_index++)
            work={1'b0,work[31:1]} ^ (32'hedb88320 & {32{work[0]^octet[bit_index]}});
        update_crc=work;
    endfunction

    always @* begin : process_word
        logic [7:0] octet,expected_octet;
        logic control,idle,first_start_allowed;
        next_frame=frame;
        next_verdict='0;
        finished=0;
        first_start_allowed=1;
        expected_octet=0;
        for (integer lane=0; lane<8; lane++) begin
            octet=s_rxd[8*lane+:8];
            control=(s_rxc[lane] === 1'b1);
            idle=control && (octet === IDLE_CHAR);
            if (finished) begin
                if (!idle && next_verdict.error_code==GOOD)
                    next_verdict.error_code=BAD_SYMBOL;
            end else if (next_frame.phase==SEARCH) begin
                if (control && octet === START_CHAR) begin
                    next_frame.phase=PREAMBLE;
                    next_frame.preamble_octets=0;
                    next_frame.start_lane=3'(lane);
                    next_frame.error_code=(lane==0 || (lane==4 && first_start_allowed)) ? GOOD : BAD_START;
                    next_frame.wire_octets=0;
                    next_frame.crc=32'hffffffff;
                    next_frame.tail=0;
                end
                first_start_allowed=first_start_allowed && idle;
            end else if (control && ((octet === TERMINATE_CHAR) || idle)) begin
                finished=1;
                next_verdict.terminated=(octet === TERMINATE_CHAR);
                next_verdict.error_code=next_frame.error_code;
                if (next_verdict.error_code==GOOD && next_frame.phase==PREAMBLE)
                    next_verdict.error_code=BAD_PREAMBLE;
                if (next_verdict.error_code==GOOD && idle)
                    next_verdict.error_code=BAD_SYMBOL;
                next_verdict.start_lane=next_frame.start_lane;
                next_verdict.end_lane=3'(lane);
                next_verdict.length=next_frame.wire_octets>=4 ? next_frame.wire_octets-16'd4 : 16'd0;
                next_verdict.received=next_frame.wire_octets>=4 ? next_frame.tail : 32'd0;
                next_verdict.computed=~next_frame.crc;
                next_frame.phase=SEARCH;
            end else if (next_frame.phase==PREAMBLE) begin
                expected_octet=next_frame.preamble_octets==6 ? 8'hd5 : 8'h55;
                if (next_frame.error_code==GOOD && (s_rxc[lane] !== 1'b0 || octet !== expected_octet))
                    next_frame.error_code=BAD_PREAMBLE;
                if (next_frame.preamble_octets==6)
                    next_frame.phase=BODY;
                else
                    next_frame.preamble_octets=next_frame.preamble_octets+3'd1;
            end else if (s_rxc[lane] === 1'b0) begin
                if (next_frame.wire_octets>=4)
                    next_frame.crc=update_crc(next_frame.crc,next_frame.tail[7:0]);
                next_frame.tail={octet,next_frame.tail[31:8]};
                if (next_frame.wire_octets!=16'hffff)
                    next_frame.wire_octets=next_frame.wire_octets+16'd1;
            end else if (next_frame.error_code==GOOD) begin
                next_frame.error_code=BAD_SYMBOL;
            end
        end
        if (finished && next_verdict.error_code==GOOD) begin
            if (next_frame.wire_octets<4 || int'(next_verdict.length)<MIN_BODY || int'(next_verdict.length)>MAX_BODY)
                next_verdict.error_code=BAD_LENGTH;
            else begin
                case (next_verdict.received == next_verdict.computed)
                    1'b1: next_verdict.error_code=GOOD;
                    default: next_verdict.error_code=BAD_FCS;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            frame<='0;
            verdict<='0;
            queued<=0;
        end else if (s_ready) begin
            queued<=s_valid && finished;
            if (s_valid) begin
                frame<=next_frame;
                if (finished) verdict<=next_verdict;
            end
        end
    end
endmodule
