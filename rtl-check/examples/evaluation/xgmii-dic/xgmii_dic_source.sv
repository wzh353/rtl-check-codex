`timescale 1ns/1ps
module xgmii_dic_source #(
    parameter bit ENABLE_DIC=1
) (
    input  logic        clk,rst_n,
    input  logic        s_valid,
    output logic        s_ready,
    input  logic [10:0] s_length,
    input  logic [7:0]  s_seed,
    output logic [63:0] m_txd,
    output logic [7:0]  m_txc,
    output logic [1:0]  m_deficit
);
    localparam [2:0] IDLE=0, PREAMBLE=1, BODY=2, FCS=3, TERMINATE=4;
    localparam [7:0] IDLE_CHAR=8'h07, START_CHAR=8'hfb, TERMINATE_CHAR=8'hfd;

    typedef struct packed {
        logic [2:0] phase,preamble_index;
        logic [10:0] remaining_body;
        logic [7:0] body_byte;
        logic [31:0] crc;
        logic [1:0] fcs_index,deficit,planned_deficit;
        logic [4:0] wait_slots;
    } tx_t;
    tx_t state,next_state;
    logic pending;
    logic [10:0] pending_length;
    logic [7:0] pending_seed;
    logic [63:0] word_data;
    logic [7:0] word_control;

    // A queued descriptor can be replaced if it starts at lane 0 or 4 this word.
    // The minimum gap prevents a Terminate and a new Start in the same word.
    assign s_ready=rst_n && (!pending || (state.phase==IDLE && state.wait_slots<=5'd4));
    assign m_deficit=state.deficit;

    function automatic [31:0] crc_byte(input [31:0] previous,input [7:0] octet);
        logic [31:0] work;
        work=previous;
        for (integer bit_index=0;bit_index<8;bit_index++)
            work={1'b0,work[31:1]} ^ (32'hedb88320 & {32{work[0]^octet[bit_index]}});
        crc_byte=work;
    endfunction

    always @* begin : plan_word
        logic [4:0] gap_budget;
        logic [1:0] alignment;
        next_state=state;
        word_data={8{IDLE_CHAR}};
        word_control='1;
        gap_budget=0;
        alignment=0;

        for (integer lane=0;lane<8;lane++) begin
            case (next_state.phase)
                IDLE: begin
                    if (next_state.wait_slots!=0) begin
                        next_state.wait_slots=next_state.wait_slots-5'd1;
                    end else if (lane==0 || lane==4) begin
                        if (pending) begin
                            word_data[8*lane+:8]=START_CHAR;
                            next_state.phase=PREAMBLE;
                            next_state.preamble_index=0;
                            next_state.remaining_body=pending_length;
                            next_state.body_byte=pending_seed;
                            next_state.crc=32'hffffffff;
                            next_state.fcs_index=0;
                            next_state.deficit=next_state.planned_deficit;
                        end else begin
                            next_state.deficit=0;
                            next_state.planned_deficit=0;
                        end
                    end
                end
                PREAMBLE: begin
                    word_control[lane]=0;
                    word_data[8*lane+:8]=next_state.preamble_index==6 ? 8'hd5 : 8'h55;
                    if (next_state.preamble_index==6)
                        next_state.phase=next_state.remaining_body==0 ? FCS : BODY;
                    else
                        next_state.preamble_index=next_state.preamble_index+3'd1;
                end
                BODY: begin
                    word_control[lane]=0;
                    word_data[8*lane+:8]=next_state.body_byte;
                    next_state.crc=crc_byte(next_state.crc,next_state.body_byte);
                    next_state.body_byte=next_state.body_byte+8'd1;
                    if (next_state.remaining_body==1) next_state.phase=FCS;
                    next_state.remaining_body=next_state.remaining_body-11'd1;
                end
                FCS: begin
                    word_control[lane]=0;
                    word_data[8*lane+:8]=~next_state.crc[7:0];
                    next_state.crc={8'b0,next_state.crc[31:8]};
                    if (next_state.fcs_index==3) next_state.phase=TERMINATE;
                    else next_state.fcs_index=next_state.fcs_index+2'd1;
                end
                TERMINATE: begin
                    word_data[8*lane+:8]=TERMINATE_CHAR;
                    next_state.phase=IDLE;
                    if (ENABLE_DIC) begin
                        gap_budget=5'd12+{3'b0,next_state.deficit};
                        alignment=2'(lane)+gap_budget[1:0];
                        next_state.wait_slots=gap_budget-{3'b0,alignment}-5'd1;
                        next_state.planned_deficit=alignment;
                    end else begin
                        alignment=2'd0-2'(lane);
                        next_state.wait_slots=5'd11+{3'b0,alignment};
                        next_state.planned_deficit=0;
                    end
                end
                default: next_state='0;
            endcase
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state<='0;
            pending<=0;
            pending_length<=0;
            pending_seed<=0;
            m_txd<={8{IDLE_CHAR}};
            m_txc<='1;
        end else begin
            state<=next_state;
            m_txd<=word_data;
            m_txc<=word_control;
            if (s_ready) begin
                pending<=s_valid;
                if (s_valid) begin
                    pending_length<=s_length;
                    pending_seed<=s_seed;
                end
            end
        end
    end
endmodule
