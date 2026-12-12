`timescale 1ns/1ps
module baser_scrambler_tb;
    logic clk=0, rst_n=1, inject_enable=1;
    logic s_valid=0, m_ready=0;
    logic [1:0] s_header=0;
    logic [63:0] s_payload=0;
    wire s_ready, link_valid, link_ready, m_valid;
    wire [1:0] link_header,m_header;
    wire [63:0] link_payload,wire_payload,m_payload;
    localparam logic [63:0] FLIP=64'h2000000000000000;
    integer physical_words=0;
    logic [63:0] error_mask=FLIP;
    baser_payload_loop dut(.*);
    always @(negedge clk)
        error_mask <= (inject_enable && physical_words==0) ? FLIP : 64'b0;

    localparam logic [63:0] RAW_A=64'h0123456789abcdef;
    localparam logic [63:0] RAW_B=64'hfedcba9876543210;
    localparam logic [63:0] RAW_C=64'h0f1e2d3c4b5a6978;
    localparam logic [63:0] RAW_D=64'h1122334455667788;
    localparam logic [63:0] RAW_E=64'hcccc3333aaaa5555;
    localparam logic [63:0] RAW_F=64'h55aa00ff12345678;
    localparam logic [63:0] TX_A=64'h6b3a4d6789abcdef;
    localparam logic [63:0] TX_B=64'hd967221875542ee3;
    localparam logic [63:0] TX_C=64'h67614d58991e35f9;
    localparam logic [63:0] TX_D=64'h8eee3fc287a4a313;
    localparam logic [63:0] TX_E=64'h7364c68bd7ab269a;
    localparam logic [63:0] RX_A=64'h2123456789abcdef;
    localparam logic [63:0] RX_B=64'hfe5cba8876543210;
    string scene;
    logic [3:0] expected_control;
    logic [65:0] expected_link,expected_delivery;
    logic [63:0] expected_error,expected_wire;
    wire [3:0] control={s_ready,link_valid,link_ready,m_valid};
    event driven, checked_control, checked_link, checked_delivery;
    integer checks=0, sources=0, transfers=0, deliveries=0, link_checks=0, output_checks=0;

    task automatic put(input [1:0] hdr,input [63:0] payload);
        s_valid=1; s_header=hdr; s_payload=payload;
    endtask

    task automatic tick(input string label,input [3:0] ctl,input [65:0] tx=0,input [65:0] rx=0,input [63:0] flip=0);
        scene=label; expected_control=ctl; expected_link=tx; expected_delivery=rx;
        expected_error=flip; expected_wire=tx[63:0]^flip;
        -> driven;
        #5; clk=1;
        #5; clk=0;
    endtask

    always @(posedge clk) begin
        -> checked_control;
        if (control !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,control);
        checks=checks+1;
        if (!rst_n) physical_words<=0;
        if (rst_n && s_valid && s_ready) sources=sources+1;
        if (rst_n && m_valid && m_ready) deliveries=deliveries+1;
        if (rst_n && link_valid && link_ready) begin
            physical_words<=physical_words+1;
            transfers=transfers+1;
        end
        if (expected_control[2]) begin
            -> checked_link;
            if ({link_header,link_payload,wire_payload,error_mask} !== {expected_link,expected_wire,expected_error})
                $fatal(1,"%s expected link header=%b TX=%h wire=%h mask=%h actual header=%b TX=%h wire=%h mask=%h",
                       scene,expected_link[65:64],expected_link[63:0],expected_wire,expected_error,
                       link_header,link_payload,wire_payload,error_mask);
            link_checks=link_checks+1;
        end
        if (expected_control[0]) begin
            -> checked_delivery;
            if ({m_header,m_payload} !== expected_delivery)
                $fatal(1,"%s expected delivery header=%b payload=%h actual header=%b payload=%h",
                       scene,expected_delivery[65:64],expected_delivery[63:0],m_header,m_payload);
            output_checks=output_checks+1;
        end
    end

    initial begin
        #1; rst_n=0;
        tick("Reset both codec histories",4'b0000);
        rst_n=1; put(2'b01,RAW_A);
        tick("Accept payload A",4'b1010);
        put(2'b10,RAW_B);
        tick("Flip wire bit 61 of A while accepting payload B",4'b1110,{2'b01,TX_A},0,FLIP);
        put(2'b01,RAW_C);
        tick("Backpressure holds A and B while source offers C",4'b0101,{2'b10,TX_B},{2'b01,RX_A});
        tick("A second stalled edge does not advance either history",4'b0101,{2'b10,TX_B},{2'b01,RX_A});
        m_ready=1;
        tick("Deliver A while the two stages consume B and C",4'b1111,{2'b10,TX_B},{2'b01,RX_A});
        m_ready=0; s_valid=0;
        tick("Observe block C code and two delayed errors in B",4'b0101,{2'b01,TX_C},{2'b10,RX_B});
        m_ready=1; put(2'b10,RAW_D);
        tick("Deliver B and accept D",4'b1111,{2'b01,TX_C},{2'b10,RX_B});
        s_valid=0;
        tick("Deliver C after the last propagated error",4'b1111,{2'b10,TX_D},{2'b01,RAW_C});
        tick("Deliver D after a source bubble",4'b1011,0,{2'b10,RAW_D});
        m_ready=0; put(2'b01,RAW_E);
        tick("Queue a new word before resetting",4'b1010);
        put(2'b10,RAW_F);
        tick("Fill both stages before reset",4'b1110,{2'b01,TX_E});
        rst_n=0; s_valid=0; inject_enable=0;
        tick("Reset discards the pending channel and receive words",4'b0000);
        rst_n=1; put(2'b01,RAW_A);
        tick("Accept A again after reseeding both codecs",4'b1010);
        s_valid=0;
        tick("The fresh copy of A has the first transmit vector",4'b1110,{2'b01,TX_A});
        m_ready=1;
        tick("Deliver the fresh uncorrupted copy of A",4'b1011,0,{2'b01,RAW_A});
        tick("Return to empty",4'b1010);
        $display("BASER_SCRAMBLER_PASS checks=%0d inputs=%0d links=%0d outputs=%0d link_checks=%0d output_checks=%0d",
                 checks,sources,transfers,deliveries,link_checks,output_checks);
        $finish;
    end
endmodule
