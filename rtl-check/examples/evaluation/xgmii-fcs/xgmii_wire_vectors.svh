    localparam integer MAX_TEST_BYTES=65536;
    reg [63:0] wire_words[0:MAX_TEST_BYTES/8+3];
    reg [7:0] wire_controls[0:MAX_TEST_BYTES/8+3];
    integer word_count;

    function automatic [7:0] body_byte(input integer index,input logic [7:0] salt);
        case (index)
            0: body_byte=8'hfb;
            1: body_byte=8'hfd;
            2: body_byte=8'hfe;
            default: body_byte=salt+8'(17*index);
        endcase
    endfunction

    task automatic put_octet(input integer position,input logic control,input logic [7:0] octet);
        wire_words[position/8][8*(position%8)+:8]=octet;
        wire_controls[position/8][position%8]=control;
    endtask

    task automatic frame_words(input integer start,input integer length,input logic [7:0] salt,
                               input logic [31:0] wire_fcs,input integer flip_at=-1,input integer error_before=-1,
                               input integer bad_preamble=-1);
        integer position;
        word_count=(start+8+length+4+(error_before>=0 ? 1 : 0)+1+7)/8;
        for (integer i=0; i<word_count; i++) begin
            wire_words[i]=64'h0707070707070707;
            wire_controls[i]=8'hff;
        end

        position=start;
        put_octet(position,1,8'hfb);
        position++;
        for (integer i=0; i<7; i++) begin
            put_octet(position,0,(i==6 ? 8'hd5 : 8'h55) ^ (i==bad_preamble ? 8'h01 : 8'h00));
            position++;
        end
        for (integer i=0; i<length; i++) begin
            if (i==error_before) begin
                put_octet(position,1,8'hfe);
                position++;
            end
            put_octet(position,0,body_byte(i,salt) ^ (i==flip_at ? 8'h01 : 8'h00));
            position++;
        end
        for (integer i=0; i<4; i++) begin
            put_octet(position,0,wire_fcs[8*i+:8]);
            position++;
        end
        put_octet(position,1,8'hfd);
    endtask
