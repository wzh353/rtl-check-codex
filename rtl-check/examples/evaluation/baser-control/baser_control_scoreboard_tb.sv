`timescale 1ns/1ps
module baser_control_scoreboard_tb #(parameter integer RUN=0);
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,s_valid=0,m_ready=1;
    logic [1:0] s_header=0;
    logic [63:0] s_payload=0;
    wire s_ready,m_valid,m_bad_block;
    wire [63:0] m_rxd;
    wire [7:0] m_rxc;
    wire [2:0] m_error;
    baser_block_decoder dut(.*);

    localparam [63:0] ERROR_WORD={8{8'hfe}};
    localparam [62:0] CONTROL_CODES={7'h78,7'h66,7'h55,7'h4b,7'h33,7'h2d,7'h1e,7'h06,7'h00};
    localparam [71:0] CONTROL_BYTES=72'hf7dcbc7c3c1cfe0607;
    integer c_pos[0:7],o_pos[0:7];
    logic [63:0] padding;
    integer checks=0;

    function automatic [63:0] roles(input logic [7:0] code);
        case (code)
            8'h1e: roles="CCCCCCCC";
            8'h2d: roles="CCCCODDD";
            8'h33: roles="CCCCSDDD";
            8'h4b: roles="ODDDCCCC";
            8'h55: roles="ODDDODDD";
            8'h66: roles="ODDDSDDD";
            8'h78: roles="SDDDDDDD";
            8'h87: roles="TCCCCCCC";
            8'h99: roles="DTCCCCCC";
            8'haa: roles="DDTCCCCC";
            8'hb4: roles="DDDTCCCC";
            8'hcc: roles="DDDDTCCC";
            8'hd2: roles="DDDDDTCC";
            8'he1: roles="DDDDDDTC";
            8'hff: roles="DDDDDDDT";
            default: roles=0;
        endcase
    endfunction

    task automatic assemble(input logic [7:0] kind,
                            output logic [63:0] packed_block,data,
                            output logic [7:0] ctrl);
        logic [63:0] format;
        integer cursor,select_code;
        format=roles(kind);
        packed_block={56'b0,kind};
        data=0;
        ctrl='1;
        padding=0;
        cursor=8;
        for (integer lane=0; lane<8; lane++) begin
            c_pos[lane]=-1;
            o_pos[lane]=-1;
            if (lane==4 && format[63:56]=="O") cursor+=4;
            case (format[(7-lane)*8+:8])
                "D": begin
                    data[lane*8+:8]=kind ^ 8'(lane*29+61);
                    packed_block[cursor+:8]=data[lane*8+:8];
                    ctrl[lane]=0;
                    cursor+=8;
                end
                "C": begin
                    select_code=(int'(kind)+lane) % 9;
                    c_pos[lane]=cursor;
                    packed_block[cursor+:7]=CONTROL_CODES[select_code*7+:7];
                    data[lane*8+:8]=CONTROL_BYTES[select_code*8+:8];
                    cursor+=7;
                end
                "O": begin
                    o_pos[lane]=lane==0 ? cursor+24 : cursor;
                    data[lane*8+:8]=8'h9c;
                    if (lane!=0) cursor+=4;
                end
                "S": begin
                    data[lane*8+:8]=8'hfb;
                    if (lane==4)
                        for (integer i=0; i<4; i++) begin padding[cursor]=1; cursor++; end
                end
                "T": begin
                    data[lane*8+:8]=8'hfd;
                    for (integer i=lane+1; i<8; i++) begin padding[cursor]=1; cursor++; end
                end
                default: $fatal(1,"No layout for type %h",kind);
            endcase
        end
        if (cursor!=64) $fatal(1,"Reference packed %0d bits for type %h",cursor,kind);
    endtask

    task automatic verify(input string label,
                          input logic [1:0] header,
                          input logic [63:0] block_bits,
                          input logic [2:0] reason,
                          input logic [7:0] ctrl=8'hff,
                          input logic [63:0] data=ERROR_WORD);
        @(negedge clk);
        s_valid=1;
        s_header=header;
        s_payload=block_bits;
        @(posedge clk);
        if (s_ready !== 1'b1) $fatal(1,"Independent %s did not accept the word",label);
        #1;
        if ({m_valid,m_error,m_bad_block,m_rxc,m_rxd} !== {1'b1,reason,(reason!=0),ctrl,data})
            $fatal(1,"Independent %s h=%b payload=%h expected reason=%0d rxc=%h rxd=%h actual valid=%b reason=%0d bad=%b rxc=%h rxd=%h",
                   label,header,block_bits,reason,ctrl,data,m_valid,m_error,m_bad_block,m_rxc,m_rxd);
        checks++;
    endtask

    task automatic all_layouts;
        logic [63:0] packed_block,data,raw;
        logic [7:0] ctrl,kind;
        integer good=0,bad=0;
        for (integer id=0; id<256; id++) begin
            kind=8'(id);
            if (roles(kind)==0) begin
                verify($sformatf("type sweep reserved %h",kind),2'b01,{56'b0,kind},2);
                bad++;
            end else begin
                assemble(kind,packed_block,data,ctrl);
                verify($sformatf("type sweep legal %h",kind),2'b01,packed_block,0,ctrl,data);
                good++;
            end
            raw={56'hb4fd9c5c061ffb,kind};
            verify("data low byte sweep",2'b10,raw,0,0,raw);
        end
        if (good!=15 || bad!=241 || checks!=512) $fatal(1,"Wrong type sweep counts");
        $display("BASER_LAYOUTS legal=15 reserved=241 raw_data=256 checks=512");
    endtask

    task automatic all_fields;
        logic [7:0] kind,ctrl;
        logic [63:0] packed_block,data,altered,expected;
        integer hit,c_checks=0,o_checks=0,r_checks=0;
        for (integer id=0; id<256; id++) begin
            kind=8'(id);
            if (roles(kind)!=0) begin
                assemble(kind,packed_block,data,ctrl);
                for (integer lane=0; lane<8; lane++) begin
                    if (c_pos[lane]>=0)
                        for (integer code=0; code<128; code++) begin
                            altered=packed_block;
                            altered[c_pos[lane]+:7]=7'(code);
                            hit=-1;
                            for (integer slot=0; slot<9; slot++)
                                if (CONTROL_CODES[slot*7+:7]==7'(code)) hit=slot;
                            if (hit<0)
                                verify($sformatf("invalid C type=%h lane=%0d code=%h",kind,lane,7'(code)),2'b01,altered,4);
                            else begin
                                expected=data;
                                expected[lane*8+:8]=CONTROL_BYTES[hit*8+:8];
                                verify($sformatf("valid C type=%h lane=%0d code=%h",kind,lane,7'(code)),2'b01,altered,0,ctrl,expected);
                            end
                            c_checks++;
                        end
                    if (o_pos[lane]>=0)
                        for (integer code=0; code<16; code++) begin
                            altered=packed_block;
                            altered[o_pos[lane]+:4]=4'(code);
                            if (code==0 || code==15) begin
                                expected=data;
                                expected[lane*8+:8]=code==0 ? 8'h9c : 8'h5c;
                                verify($sformatf("valid O type=%h lane=%0d code=%h",kind,lane,4'(code)),2'b01,altered,0,ctrl,expected);
                            end else
                                verify($sformatf("invalid O type=%h lane=%0d code=%h",kind,lane,4'(code)),2'b01,altered,5);
                            o_checks++;
                        end
                end
                for (integer bit_index=0; bit_index<64; bit_index++)
                    if (padding[bit_index]) begin
                        altered=packed_block;
                        altered[bit_index]=1;
                        verify($sformatf("reserved padding type=%h bit=%0d",kind,bit_index),2'b01,altered,3);
                        r_checks++;
                    end
            end
        end
        verify("header takes priority over type",2'b11,64'h1f,1);
        verify("type takes priority over C",2'b01,64'h7f1f,2);
        verify("padding takes priority over C",2'b01,64'h0000001000007f33,3);
        verify("C takes priority over O",2'b01,64'h0000001000007f2d,4);
        if (c_checks!=6144 || o_checks!=80 || r_checks!=36 || checks!=6264) $fatal(1,"Wrong field sweep counts");
        $display("BASER_FIELDS c=6144 o=80 padding=36 priority=4 checks=6264");
    endtask

    task automatic four_state;
        verify("unknown sync X",2'bx1,64'h1e,1);
        verify("unknown sync Z",2'b1z,64'h1e,1);
        verify("unknown type X",2'b01,64'h1x,2);
        verify("unknown type Z",2'b01,64'h1z,2);
        verify("unknown C X",2'b01,64'h0x1e,4);
        verify("unknown C Z",2'b01,64'h0z1e,4);
        verify("unknown O X",2'b01,64'h0000000xccbbaa4b,5);
        verify("unknown O Z",2'b01,64'h000000z00000002d,5);
        verify("unknown pad X",2'b01,64'h332211x000000033,3);
        verify("unknown pad Z",2'b01,64'h0000000000000z87,3);
        verify("raw XZ bytes",2'b10,64'hfexz7c000011cczz,0,0,64'hfexz7c000011cczz);
        verify("start with data XZ",2'b01,64'hx1z2330000000033,0,8'h1f,64'hx1z233fb07070707);
        verify("terminate final lane with data XZ",2'b01,64'hz7x65544332211ff,0,8'h80,64'hfdz7x65544332211);
        if (checks!=13) $fatal(1,"Wrong four-state counts");
        $display("BASER_FOUR_STATE rejects=10 preserves=3 checks=13");
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n=1;
        case (RUN)
            0: all_layouts();
            1: all_fields();
            2: four_state();
            default: $fatal(1,"Unknown scoreboard run %0d",RUN);
        endcase
        @(negedge clk);
        s_valid=0;
        @(posedge clk);
        #1;
        if (m_valid !== 1'b0 || m_bad_block !== 1'b0) $fatal(1,"Independent queue did not empty");
        $display("BASER_CONTROL_SCOREBOARD_PASS");
        $finish;
    end
endmodule
