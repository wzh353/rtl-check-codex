`timescale 1ns/1ps
module history_tb #(parameter integer WORD_BITS=24, SLOT_BITS=32);
    reg bclk=0, rst_n=0, ws=1, sd=0;
    wire word_valid, sample_channel;
    wire [WORD_BITS-1:0] sample;
    i2s_rx #(.WORD_BITS(WORD_BITS),.SLOT_BITS(SLOT_BITS)) receiver(.*);
    always #7 bclk=~bclk;

    reg [WORD_BITS-1:0] held=0;
    reg held_channel=0;
    integer compared=0, published=0;
    task automatic beat(input reg reset_level, select_bit, data_bit, expect_word, channel,
                        input reg [WORD_BITS-1:0] audio, input string context_name);
        @(negedge bclk);
        rst_n=reset_level; ws=select_bit; sd=data_bit;
        @(posedge bclk); #2;
        if (!reset_level) begin held=0; held_channel=0; end
        else if (expect_word) begin held=audio; held_channel=channel; published=published+1; end
        if (word_valid !== expect_word || sample !== held || sample_channel !== held_channel)
            $fatal(1,"%s at edge %0d expected=%b/%b/%h actual=%b/%b/%h",context_name,compared,
                   expect_word,held_channel,held,word_valid,sample_channel,sample);
        compared=compared+1;
    endtask

    task automatic send(input reg channel, input reg [WORD_BITS-1:0] payload,
                        input integer length, reset_at, input string context_name);
        integer j;
        reg pin;
        for (j=0;j<length;j=j+1) begin
            if (j<WORD_BITS) pin=payload[WORD_BITS-1-j];
            else pin=(j%3)==0 ? 1'bz : (j%3)==1 ? 1'bx : ~channel;
            beat(j!=reset_at, j==length-1 ? ~channel : channel, pin,
                 j==length-1 && length==SLOT_BITS && reset_at<0, channel, payload, context_name);
        end
    endtask

    reg [31:0] pattern=32'h89abcdef;
    integer i;
    initial begin
        beat(0,1,0,0,0,0,"reset");
        repeat(6) beat(1,1,1,0,0,0,"startup partial slot");
        beat(1,0,1,0,0,0,"first boundary");
        send(0,32'h810003,SLOT_BITS,-1,"first complete slot");
        send(1,32'h6efffe,SLOT_BITS-2,-1,"short slot");
        send(0,32'h812345,SLOT_BITS,-1,"recover from short slot");
        send(1,32'h010203,SLOT_BITS+3,-1,"long slot");
        send(0,32'hffffff,SLOT_BITS,5,"reset inside slot");
        send(1,32'h010101,SLOT_BITS,-1,"recover from reset");
        for (i=0;i<256;i=i+1) begin
            pattern={pattern[30:0],pattern[31]^pattern[21]^pattern[1]^pattern[0]};
            if (WORD_BITS==8) send(i[0],i[7:0],SLOT_BITS,-1,"all eight-bit payloads");
            else send(i[0],pattern[WORD_BITS-1:0],SLOT_BITS,-1,"stereo history");
        end
        if (published!=259 || compared!=8+262*SLOT_BITS+1) $fatal(1,"Incomplete independent history");
        $display("I2S_HISTORY word=%0d slot=%0d publications=%0d edge_checks=%0d",WORD_BITS,SLOT_BITS,published,compared);
        $display("HISTORY_PASS"); $finish;
    end
endmodule
