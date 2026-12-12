`timescale 1ns/1ps
module baser_scrambler_scoreboard_tb #(
    parameter int DATA_WIDTH=64,
    parameter int WORDS=48
);
    logic clk=0, rst_n=0, s_valid=0, m_ready=0;
    logic [1:0] s_header=0;
    logic [DATA_WIDTH-1:0] s_payload=0, error_mask=0;
    wire s_ready, link_valid, link_ready, m_valid;
    wire [1:0] link_header, m_header;
    wire [DATA_WIDTH-1:0] link_payload, wire_payload, m_payload;
    baser_payload_loop #(.DATA_WIDTH(DATA_WIDTH)) dut(.*);
    always #5 clk=~clk;

    logic encoded_bits [0:WORDS*DATA_WIDTH-1];
    logic [DATA_WIDTH-1:0] link_expected [0:WORDS-1];
    int source_count=0, wire_count=0, delivery_count=0;
    int input_stalls=0, link_stalls=0, output_stalls=0, xz_headers=0, changed_bits=0, channel_flips=0, simultaneous=0;
    bit source_taken=0;

    function automatic logic [DATA_WIDTH-1:0] source_word(input int position);
        logic [63:0] mixed;
        mixed=64'h9e3779b97f4a7c15*(position+64'd1);
        mixed=mixed^(mixed>>21)^(mixed<<13);
        for (int i=0; i<DATA_WIDTH; i=i+1)
            source_word[i]=mixed[i%64];
    endfunction

    function automatic logic [1:0] header_for(input int position);
        case (position%7)
            1: header_for=2'bz1;
            4: header_for=2'b0x;
            default: header_for=position%2 ? 2'b01 : 2'b10;
        endcase
    endfunction

    function automatic bit line_error(input int position);
        return position==61 || position==171 || position==410;
    endfunction

    function automatic logic [DATA_WIDTH-1:0] chopped_errors(input int word_index);
        for (int i=0; i<DATA_WIDTH; i=i+1)
            chopped_errors[i]=line_error(word_index*DATA_WIDTH+i);
    endfunction

    function automatic logic [DATA_WIDTH-1:0] expected_error_effect(input int word_index);
        int absolute;
        for (int i=0; i<DATA_WIDTH; i=i+1) begin
            absolute=word_index*DATA_WIDTH+i;
            expected_error_effect[i]=line_error(absolute)^line_error(absolute-39)^line_error(absolute-58);
        end
    endfunction

    always @(posedge clk) begin : scoreboard
        logic [DATA_WIDTH-1:0] raw, transformed, expected_rx, expected_mask;
        bit tx_pending, rx_pending, expected_link_ready, expected_source_ready;
        int index;
        if (rst_n) begin
            tx_pending=source_count>wire_count;
            rx_pending=wire_count>delivery_count;
            expected_link_ready=!rx_pending || m_ready;
            expected_source_ready=!tx_pending || expected_link_ready;
            if ({s_ready,link_ready,link_valid,m_valid} !== {expected_source_ready,expected_link_ready,tx_pending,rx_pending})
                $fatal(1,"Elastic capacity mismatch source=%0d wire=%0d delivery=%0d",source_count,wire_count,delivery_count);
            if (s_valid && !s_ready) input_stalls=input_stalls+1;
            if (link_valid && !link_ready) link_stalls=link_stalls+1;
            if (m_valid && !m_ready) output_stalls=output_stalls+1;
            if (m_valid && m_ready && link_valid && link_ready && s_valid && s_ready) simultaneous=simultaneous+1;

            if (rx_pending) begin
                raw=source_word(delivery_count);
                expected_rx=raw^expected_error_effect(delivery_count);
                if (m_header !== header_for(delivery_count) || m_payload !== expected_rx)
                    $fatal(1,"Independent RX word=%0d expected header=%b payload=%h actual header=%b payload=%h",
                           delivery_count,header_for(delivery_count),expected_rx,m_header,m_payload);
                if (m_ready) begin
                    for (int i=0; i<DATA_WIDTH; i=i+1)
                        if (m_payload[i] !== raw[i]) changed_bits=changed_bits+1;
                    if ((^m_header)===1'bx) xz_headers=xz_headers+1;
                    delivery_count=delivery_count+1;
                end
            end
            if (tx_pending) begin
                expected_mask=chopped_errors(wire_count);
                if (link_header !== header_for(wire_count) || link_payload !== link_expected[wire_count] ||
                    error_mask !== expected_mask || wire_payload !== (link_expected[wire_count]^expected_mask))
                    $fatal(1,"Independent TX word=%0d expected header=%b payload=%h actual header=%b payload=%h",
                           wire_count,header_for(wire_count),link_expected[wire_count],link_header,link_payload);
                if (link_ready) begin
                    for (int i=0; i<DATA_WIDTH; i=i+1)
                        if (wire_payload[i] !== link_payload[i]) channel_flips=channel_flips+1;
                    wire_count=wire_count+1;
                end
            end
            source_taken=s_valid && s_ready;
            if (source_taken) begin
                raw=source_word(source_count);
                if (s_header !== header_for(source_count) || s_payload !== raw)
                    $fatal(1,"Source stimulus mismatch at word %0d",source_count);
                for (int i=0; i<DATA_WIDTH; i=i+1) begin
                    index=source_count*DATA_WIDTH+i;
                    transformed[i]=raw[i] ^ (index<39 ? 1'b1 : encoded_bits[index-39])
                                         ^ (index<58 ? 1'b1 : encoded_bits[index-58]);
                    encoded_bits[index]=transformed[i];
                end
                link_expected[source_count]=transformed;
                source_count=source_count+1;
            end
        end
    end

    initial begin : stimulus
        int cycle;
        repeat (2) @(negedge clk);
        rst_n=1;
        cycle=0;
        while (cycle<1200 && delivery_count<WORDS) begin
            if (!s_valid || source_taken) begin
                s_valid=source_count<WORDS && (cycle%7!=3);
                s_header=header_for(source_count);
                s_payload=source_word(source_count);
            end
            error_mask=chopped_errors(wire_count);
            m_ready=cycle>16 && (cycle%17>5 || cycle%13==1);
            @(negedge clk);
            cycle=cycle+1;
        end
        s_valid=0; m_ready=1; error_mask=0;
        repeat (4) @(negedge clk);
        if (source_count!=WORDS || wire_count!=WORDS || delivery_count!=WORDS || changed_bits!=9 || channel_flips!=3 ||
            input_stalls==0 || link_stalls==0 || output_stalls==0 || xz_headers==0 || simultaneous==0)
            $fatal(1,"Incomplete serial comparison source=%0d wire=%0d output=%0d changed=%0d errors=%0d",
                   source_count,wire_count,delivery_count,changed_bits,channel_flips);
        $display("BASER_PAYLOAD width=%0d words=%0d bits=%0d flips=%0d decoded_changes=%0d xz_headers=%0d input_stalls=%0d link_stalls=%0d output_stalls=%0d simultaneous=%0d",
                 DATA_WIDTH,delivery_count,delivery_count*DATA_WIDTH,channel_flips,changed_bits,xz_headers,
                 input_stalls,link_stalls,output_stalls,simultaneous);
        $display("BASER_SCRAMBLER_SCOREBOARD_PASS");
        $finish;
    end
endmodule

module baser_descrambler_midstream_tb;
    localparam int DATA_WIDTH=13, WORDS=12, JOIN_AT=117;
    logic clk=0, rst_n=0, s_valid=0, m_ready=1;
    logic [1:0] s_header=2'b10;
    logic [DATA_WIDTH-1:0] s_payload=0;
    wire s_ready,m_valid;
    wire [1:0] m_header;
    wire [DATA_WIDTH-1:0] m_payload;
    baser_payload_codec #(.DATA_WIDTH(DATA_WIDTH),.DESCRAMBLE(1)) dut(.*);
    always #5 clk=~clk;
    int sent=0, received=0, seed_mismatches=0, first=-1, last=-1, bubbles=0;

    function automatic bit wire_bit(input int absolute);
        if (absolute<JOIN_AT) return 0;
        return (absolute*9+absolute/3+absolute/11)%17<8;
    endfunction

    always @(posedge clk) begin : reference
        int position, absolute;
        logic synchronized, expected;
        if (rst_n) begin
            if (s_ready !== 1'b1 || m_valid !== (sent>received))
                $fatal(1,"Midstream receive control mismatch sent=%0d received=%0d",sent,received);
            if (m_valid) begin
                if (m_header !== 2'b10) $fatal(1,"Midstream header changed");
                for (int i=0; i<DATA_WIDTH; i=i+1) begin
                    position=received*DATA_WIDTH+i;
                    absolute=JOIN_AT+position;
                    synchronized=wire_bit(absolute)^wire_bit(absolute-39)^wire_bit(absolute-58);
                    expected=wire_bit(absolute)^(position<39 ? 1'b1 : wire_bit(absolute-39))
                                               ^(position<58 ? 1'b1 : wire_bit(absolute-58));
                    if (m_payload[i] !== expected)
                        $fatal(1,"Midstream bit %0d expected %b got %b",position,expected,m_payload[i]);
                    if (m_payload[i] !== synchronized) begin
                        if (first<0) first=position;
                        last=position;
                        seed_mismatches=seed_mismatches+1;
                    end
                end
                received=received+1;
            end
            if (s_valid && s_ready) sent=sent+1;
            else bubbles=bubbles+1;
        end
    end

    initial begin
        int cycle;
        repeat (2) @(negedge clk);
        rst_n=1;
        cycle=0;
        while (cycle<100 && received<WORDS) begin
            s_valid=sent<WORDS && cycle%4!=1;
            for (int i=0; i<DATA_WIDTH; i=i+1)
                s_payload[i]=wire_bit(JOIN_AT+sent*DATA_WIDTH+i);
            @(negedge clk);
            cycle=cycle+1;
        end
        if (received!=WORDS || first!=39 || last!=57 || seed_mismatches!=19 || bubbles==0)
            $fatal(1,"Midstream convergence failed first=%0d last=%0d differences=%0d",first,last,seed_mismatches);
        $display("BASER_MIDSTREAM width=13 words=%0d first=%0d last=%0d differences=%0d recovered_at=58 bubbles=%0d",
                 received,first,last,seed_mismatches,bubbles);
        $display("BASER_MIDSTREAM_PASS");
        $finish;
    end
endmodule
