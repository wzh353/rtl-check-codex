`timescale 1ns/1ps
module baser_control_chain_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end

    logic rst_n=0,s_valid=0,m_ready=0,inject=0;
    logic [1:0] s_header=0;
    logic [63:0] s_payload=0;
    wire s_ready,link_valid,link_ready,raw_valid,raw_ready,m_valid,m_bad_block;
    wire [1:0] link_header,raw_header;
    wire [63:0] link_payload,wire_payload,raw_payload,m_rxd;
    wire [63:0] error_mask=inject ? 64'd1 : 64'd0;
    wire [7:0] m_rxc;
    wire [2:0] m_error;

    baser_payload_loop transport(
        .clk(clk),.rst_n(rst_n),.s_valid(s_valid),.s_ready(s_ready),.s_header(s_header),.s_payload(s_payload),
        .error_mask(error_mask),.link_valid(link_valid),.link_ready(link_ready),.link_header(link_header),
        .link_payload(link_payload),.wire_payload(wire_payload),.m_valid(raw_valid),.m_ready(raw_ready),
        .m_header(raw_header),.m_payload(raw_payload));
    baser_block_decoder decoder(
        .clk(clk),.rst_n(rst_n),.s_valid(raw_valid),.s_ready(raw_ready),.s_header(raw_header),.s_payload(raw_payload),
        .m_valid(m_valid),.m_ready(m_ready),.m_rxc(m_rxc),.m_rxd(m_rxd),.m_bad_block(m_bad_block),.m_error(m_error));

    localparam [63:0] RAW_B=64'h0123456789abcd1f;
    event driven,checked_flow,checked_link,checked_raw,checked_word;
    reg [8*88-1:0] scene;
    logic [5:0] expected_flow;
    logic [1:0] expected_link_header,expected_raw_header;
    logic [63:0] expected_link_payload,expected_wire_payload,expected_mask,expected_raw_payload,expected_rxd;
    logic [7:0] expected_rxc;
    logic [2:0] expected_error;
    logic expected_bad;
    integer link_accepts=0,raw_accepts=0,outputs=0;
    integer edges=0,inputs=0;

    task automatic step(input [8*88-1:0] label,
                        input logic reset_n,source_valid,sink_ready,flip,
                        input logic [1:0] header,
                        input logic [63:0] payload,
                        input logic [5:0] flow);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        s_valid=source_valid;
        m_ready=sink_ready;
        inject=flip;
        s_header=header;
        s_payload=payload;
        expected_flow=flow;
        ->driven;
        @(posedge clk);
        edges++;
        if ({s_ready,link_valid,link_ready,raw_valid,raw_ready,m_valid} !== expected_flow)
            $fatal(1,"Chain %0s bad flow expected=%b actual=%b",scene,expected_flow,{s_ready,link_valid,link_ready,raw_valid,raw_ready,m_valid});
        ->checked_flow;
        if (s_valid && s_ready) inputs++;
        if (link_valid) begin
            expected_link_header=link_accepts==0 ? 2'b01 : 2'b10;
            expected_link_payload=link_accepts==0 ? 64'h7bfff0800000001e : 64'h550a351876538d1f;
            expected_wire_payload=link_accepts==0 ? 64'h7bfff0800000001f : 64'h550a351876538d1f;
            expected_mask=link_accepts==0 ? 64'd1 : 64'd0;
            if ({link_header,link_payload,wire_payload,error_mask} !== {expected_link_header,expected_link_payload,expected_wire_payload,expected_mask})
                $fatal(1,"Chain %0s bad line symbol header=%b tx=%h wire=%h mask=%h",scene,link_header,link_payload,wire_payload,error_mask);
            ->checked_link;
            if (link_ready) link_accepts++;
        end
        if (raw_valid) begin
            expected_raw_header=raw_accepts==0 ? 2'b01 : 2'b10;
            expected_raw_payload=raw_accepts==0 ? 64'h040000800000001f : RAW_B;
            if ({raw_header,raw_payload} !== {expected_raw_header,expected_raw_payload})
                $fatal(1,"Chain %0s descrambled header=%b payload=%h",scene,raw_header,raw_payload);
            ->checked_raw;
            if (raw_ready) raw_accepts++;
        end
        if (m_valid) begin
            expected_error=outputs==0 ? 3'd2 : 3'd0;
            expected_bad=outputs==0;
            expected_rxc=outputs==0 ? 8'hff : 8'h00;
            expected_rxd=outputs==0 ? 64'hfefefefefefefefe : RAW_B;
            if ({m_error,m_bad_block,m_rxc,m_rxd} !== {expected_error,expected_bad,expected_rxc,expected_rxd})
                $fatal(1,"Chain %0s decoded error=%0d bad=%b rxc=%h rxd=%h",scene,m_error,m_bad_block,m_rxc,m_rxd);
            ->checked_word;
            if (m_ready) outputs++;
        end
    endtask

    initial begin
        step("Reset the three stages",0,0,0,0,0,0,6'b000000);
        step("Accept an all-Idle control block",1,1,0,0,2'b01,64'h1e,6'b101010);
        step("Flip link bit zero of the Idle block",1,1,0,1,2'b10,RAW_B,6'b111010);
        step("Decoder accepts control header with corrupted type 1f",1,0,0,0,0,0,6'b111110);
        step("Decoder holds the poisoned word and stalls the following data",1,0,0,0,0,0,6'b100101);
        step("Both stages retain their different pending results",1,0,0,0,0,0,6'b100101);
        step("Accept poisoned word and replace it with the data block",1,0,1,0,0,0,6'b101111);
        step("Deliver raw data with the same low byte 1f",1,0,1,0,0,0,6'b101011);
        step("Return all three stages to empty",1,0,1,0,0,0,6'b101010);
        if (edges!=9 || inputs!=2 || link_accepts!=2 || raw_accepts!=2 || outputs!=2)
            $fatal(1,"Chain did not transfer both blocks through all stages");
        @(negedge clk);
        $display("BASER_CONTROL_CHAIN_PASS edges=9 source=2 line=2 descrambled=2 delivered=2");
        $finish;
    end
endmodule
