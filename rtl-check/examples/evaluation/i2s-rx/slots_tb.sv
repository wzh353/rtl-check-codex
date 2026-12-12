`timescale 1ns/1ps
module slots_tb #(parameter integer WORD_BITS=24, SLOT_BITS=32, RANDOM_WORDS=2);
    reg bclk=0, rst_n=0, ws=1, sd=0;
    wire word_valid, sample_channel;
    wire [WORD_BITS-1:0] sample;
    i2s_rx #(.WORD_BITS(WORD_BITS),.SLOT_BITS(SLOT_BITS)) dut(.*);

    reg expected_valid, expected_channel;
    reg [WORD_BITS-1:0] expected_sample;
    reg initialized=0;
    reg [31:0] state;
    integer seed, words=0, bit_edges=0;
    string scene;
    event drove, before_edge, after_edge;

    task automatic cell_bit(input reg reset_level, select_bit, serial_bit, publish, channel,
                            input reg [WORD_BITS-1:0] value, input string label_text);
        #3;
        scene=label_text;
        {rst_n,ws,sd}={reset_level,select_bit,serial_bit};
        -> drove;
        #2; bclk=1;
        if (initialized) begin
            -> before_edge;
            if ({word_valid,sample_channel,sample} !== {expected_valid,expected_channel,expected_sample})
                $fatal(1,"Output changed between sample edges at bit %0d",bit_edges);
        end
        #1;
        expected_valid=reset_level && publish;
        if (!reset_level) begin expected_channel=0; expected_sample=0; end
        else if (publish) begin expected_channel=channel; expected_sample=value; end
        -> after_edge;
        if (word_valid !== expected_valid || sample_channel !== expected_channel || sample !== expected_sample)
            $fatal(1,"I2S bit=%0d expected=%b/%b/%h actual=%b/%b/%h",bit_edges,
                   expected_valid,expected_channel,expected_sample,word_valid,sample_channel,sample);
        if (expected_valid) words=words+1;
        initialized=1; bit_edges=bit_edges+1;
        #4; bclk=0;
    endtask

    task automatic slot(input reg channel, input reg [WORD_BITS-1:0] value, input integer index);
        integer bit_index;
        reg serial_bit, select_bit;
        string label_text;
        for (bit_index=0; bit_index<SLOT_BITS; bit_index=bit_index+1) begin
            select_bit=(bit_index==SLOT_BITS-1) ? ~channel : channel;
            if (bit_index<WORD_BITS) serial_bit=value[WORD_BITS-1-bit_index];
            else case ((bit_index+index)%4)
                0: serial_bit=1'b0;
                1: serial_bit=1'b1;
                2: serial_bit=1'bx;
                3: serial_bit=1'bz;
            endcase
            if (bit_index==SLOT_BITS-1) label_text=channel ? "Publish right slot" : "Publish left slot";
            else if (bit_index==0) label_text="First payload bit after WS";
            else if (bit_index>=WORD_BITS) label_text="Discard padding";
            else label_text="Sample payload bit";
            cell_bit(1,select_bit,serial_bit,bit_index==SLOT_BITS-1,channel,value,label_text);
        end
    endtask

    reg [WORD_BITS-1:0] value;
    integer i;
    initial begin
        if (!$value$plusargs("AUDIO_SEED=%d",seed)) seed=73;
        state=seed;
        cell_bit(0,1,0,0,0,0,"Reset receiver");
        cell_bit(1,1,1,0,0,0,"Wait for a WS boundary");
        cell_bit(1,0,1,0,0,0,"Announce first left slot");
        for (i=0;i<4+RANDOM_WORDS;i=i+1) begin
            state=state*32'd1664525+32'd1013904223;
            case(i)
                0: begin value=0; value[WORD_BITS-1]=1; value[0]=1; end
                1: begin value={WORD_BITS{1'b1}}; value[WORD_BITS-1]=0; value[0]=0; end
                2: begin value=0; value[1]=1'bx; value[3]=1'bz; end
                3: value=1;
                default: value=state[WORD_BITS-1:0];
            endcase
            slot(i[0],value,i);
        end
        if (words!=4+RANDOM_WORDS) $fatal(1,"Incomplete word sweep");
        $display("I2S_SLOTS word=%0d slot=%0d seed=%0d words=%0d edges=%0d",WORD_BITS,SLOT_BITS,seed,words,bit_edges);
        $display("SLOTS_PASS"); $finish;
    end
endmodule
