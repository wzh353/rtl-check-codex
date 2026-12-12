`timescale 1ns/1ps
module baser_control_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end

    logic rst_n=0,s_valid=0,m_ready=0;
    logic [1:0] s_header=0;
    logic [63:0] s_payload=0;
    wire s_ready,m_valid,m_bad_block;
    wire [63:0] m_rxd;
    wire [7:0] m_rxc;
    wire [2:0] m_error;
    baser_block_decoder dut(.*);

    event driven, checked_flow, checked_word;
    reg [8*96-1:0] scene;
    logic [1:0] expected_flow;
    logic [63:0] expected_rxd;
    logic [7:0] expected_rxc;
    logic [2:0] expected_error;
    integer steps=0, inputs=0, delivered=0, words=0;
    localparam [63:0] ERROR_WORD=64'hfefefefefefefefe;
    localparam [63:0] RAW=64'h80fefb7c0607001f;
    localparam [63:0] START0=64'h8877665544332278;

    task automatic step(input [8*96-1:0] label,
                        input logic reset_n,source_valid,sink_ready,
                        input logic [1:0] header,
                        input logic [63:0] payload,
                        input logic [1:0] flow,
                        input logic [2:0] reason=0,
                        input logic [7:0] ctrl=0,
                        input logic [63:0] data=0);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        s_valid=source_valid;
        m_ready=sink_ready;
        s_header=header;
        s_payload=payload;
        expected_flow=flow;
        expected_rxd=data;
        expected_rxc=ctrl;
        expected_error=reason;
        ->driven;
        @(posedge clk);
        steps++;
        if ({s_ready,m_valid} !== expected_flow)
            $fatal(1,"%0s expected flow=%b actual=%b",scene,expected_flow,{s_ready,m_valid});
        ->checked_flow;
        if (!flow[0] && m_bad_block !== 1'b0)
            $fatal(1,"%0s no presented word, bad_block=%b",scene,m_bad_block);
        if (rst_n && s_valid && s_ready) inputs++;
        if (rst_n && m_valid && m_ready) delivered++;
        if (flow[0]) begin
            words++;
            if ({m_error,m_bad_block,m_rxc,m_rxd} !== {expected_error,(expected_error!=0),expected_rxc,expected_rxd})
                $fatal(1,"%0s expected reason=%0d bad=%b rxc=%h rxd=%h actual reason=%0d bad=%b rxc=%h rxd=%h",
                       scene,expected_error,(expected_error!=0),expected_rxc,expected_rxd,m_error,m_bad_block,m_rxc,m_rxd);
            ->checked_word;
        end
    endtask

    initial begin
        step("Reset decoder",0,0,0,0,0,2'b00);
        step("Accept data with low byte 1f",1,1,0,2'b10,RAW,2'b10);
        step("Deliver raw data and accept all Idle",1,1,1,2'b01,64'h1e,2'b11,0,8'h00,RAW);
        step("Deliver Idle and accept control type 1f",1,1,1,2'b01,64'h1f,2'b11,0,8'hff,64'h0707070707070707);
        step("Reject type 1f during backpressure",1,1,0,2'b01,START0,2'b01,2,8'hff,ERROR_WORD);
        step("Hold poison and reason on a second stalled edge",1,1,0,2'b01,START0,2'b01,2,8'hff,ERROR_WORD);
        step("Deliver poison and accept Start on lane zero",1,1,1,2'b01,START0,2'b11,2,8'hff,ERROR_WORD);
        step("Deliver Start and accept Terminate on lane three",1,1,1,2'b01,64'h00000000738291b4,2'b11,0,8'h01,64'h88776655443322fb);
        step("Deliver Terminate and accept invalid sync header",1,1,1,2'b00,64'h123456789abcdef0,2'b11,0,8'hf8,64'h07070707fd738291);
        step("Deliver sync error and accept a legal Error symbol",1,1,1,2'b01,64'h1e1e,2'b11,1,8'hff,ERROR_WORD);
        step("Deliver the legal Error symbol and accept a bad C field",1,1,1,2'b01,64'h7f1e,2'b11,0,8'hff,64'h07070707070707fe);
        step("Present bad control symbol before reset",1,0,0,2'b01,0,2'b01,4,8'hff,ERROR_WORD);
        step("Reset discards the pending bad control symbol",0,0,0,0,0,2'b00);
        step("Accept sequence and signal ordered sets",1,1,1,2'b01,64'h332211f0ccbbaa55,2'b10);
        step("Deliver ordered sets on lanes zero and four",1,0,1,2'b01,0,2'b11,0,8'h11,64'h3322115cccbbaa9c);
        step("All accepted words have retired or reset",1,0,1,0,0,2'b10);
        if (steps!=16 || inputs!=9 || delivered!=8 || words!=11)
            $fatal(1,"Bad campaign counters steps=%0d inputs=%0d outputs=%0d words=%0d",steps,inputs,delivered,words);
        @(negedge clk);
        $display("BASER_CONTROL_PASS steps=16 inputs=9 outputs=8 words=11");
        $finish;
    end
endmodule
