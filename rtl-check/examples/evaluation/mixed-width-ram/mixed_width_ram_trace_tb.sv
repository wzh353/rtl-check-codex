`timescale 1ns/1ps
module mixed_width_ram_trace_tb #(parameter integer WIDE_WRITE = 0);
    localparam integer WA = WIDE_WRITE ? 6 : 8;
    localparam integer RA = WIDE_WRITE ? 8 : 6;
    localparam integer WD = WIDE_WRITE ? 32 : 8;
    localparam integer RD = WIDE_WRITE ? 8 : 32;
    localparam integer MASK = WD / 8;
    logic clk = 0;
    initial begin #1; forever #5 clk = ~clk; end

    logic rst_n = 0, wr_en = 0, rd_en = 0;
    logic [WA-1:0] wr_addr = 0;
    logic [WD-1:0] wr_data = 0;
    logic [MASK-1:0] wr_mask = 0;
    logic [RA-1:0] rd_addr = 0;
    wire dut_valid;
    wire [RD-1:0] dut_data;
    logic rd_valid;
    logic [RD-1:0] rd_data;

    // Save the settled connection before the next request edge.
    always @(negedge clk) begin
        rd_valid <= dut_valid;
        rd_data <= dut_data;
    end

    if (WIDE_WRITE) begin : narrow_read
        wire [31:0] stored;
        logic [1:0] read_lane;
        byte_ram #(.DEPTH(64), .BYTE_LANES(4), .WRITE_FIRST(1)) dut (
            .clk(clk), .rst_n(rst_n), .wr_en(wr_en), .wr_addr(wr_addr), .wr_mask(wr_mask), .wr_data(wr_data),
            .rd_en(rd_en), .rd_addr(rd_addr[7:2]), .rd_valid(dut_valid), .rd_data(stored)
        );
        always @(posedge clk)
            if (rd_en) read_lane <= rd_addr[1:0];
        assign dut_data = stored[8*read_lane +: 8];
    end else begin : wide_read
        logic response_valid = 0;
        always @(posedge clk) response_valid <= rst_n && rd_en;
        assign dut_valid = response_valid;
        mixed_width_ram dut (
            .clk(clk), .wr_en(wr_en), .wr_byte(wr_addr), .wr_data(wr_data),
            .rd_en(rd_en), .rd_word(rd_addr), .rd_data(dut_data)
        );
    end

    event driven, checked;
    logic expected_valid = 0;
    logic [RD-1:0] expected_data;
    reg [8*96-1:0] scene;
    integer edges = 0;
    localparam logic [WA+MASK+WD:0] NO_WRITE = '0;
    localparam logic [RA:0] NO_READ = '0;

    function automatic [WA+MASK+WD:0] w(input logic [WA-1:0] address, input logic [WD-1:0] data,
                                      input logic [MASK-1:0] mask);
        return {1'b1,address,mask,data};
    endfunction
    function automatic [RA:0] r(input logic [RA-1:0] address);
        return {1'b1,address};
    endfunction

    task automatic step(input [8*96-1:0] label, input logic [WA+MASK+WD:0] write_cmd, input logic [RA:0] read_cmd,
                        input logic [RD-1:0] expected = '0, input logic reset_n = 1);
        @(negedge clk);
        scene = label;
        rst_n = reset_n;
        {wr_en,wr_addr,wr_mask,wr_data} = write_cmd;
        {rd_en,rd_addr} = read_cmd;
        expected_data = expected;
        ->driven;
        @(posedge clk);
        if (dut_valid !== expected_valid || (expected_valid && dut_data !== expected_data))
            $fatal(1, "%0s expected valid=%b data=%h actual valid=%b data=%h",
                   scene, expected_valid, expected_data, dut_valid, dut_data);
        if (rd_valid !== dut_valid || rd_data !== dut_data)
            $fatal(1, "%0s sampled response changed before the assertion edge", scene);
        ->checked;
        edges++;
        // Advance only after the assertion and the waveform probe have sampled.
        #1;
        expected_valid = rst_n && rd_en;
    endtask

    initial begin
        step("Anchor the response-valid protocol", NO_WRITE, NO_READ, '0, 0);
        if (WIDE_WRITE) begin
            step("Write all four lanes of word one", w(6'h01,32'h44332211,4'b1111), NO_READ);
            step("Byte address six selects the third lane", NO_WRITE, r(8'h06));
            step("A masked write to lanes one and three misses lane two", w(6'h01,32'hc4b3a291,4'b1010), r(8'h06), 8'h33);
            step("Forward only the enabled lane two", w(6'h01,32'h5e453c12,4'b0100), r(8'h06), 8'h33);
            step("Byte address five selects lane one", w(6'h02,32'h55aa55aa,4'b1111), r(8'h05), 8'h45);
            step("A possible write to lane three misses the selected lane", w(6'bx00001,32'hdcdcdcdc,4'b1000), r(8'h05), 8'ha2);
            step("The potentially overwritten high byte is read", NO_WRITE, r(8'h07), 8'ha2);
            step("Read an unaffected lane of the same word", NO_WRITE, r(8'h06), 8'hc4);
            step("The selected mask bit is definite even when another bit is X", w(6'h01,32'h98765432,4'bx010), r(8'h05), 8'h45);
            step("Read lane three with a now-uncertain mask history", NO_WRITE, r(8'h07), 8'h54);
            step("Read an unwritten byte in another word", NO_WRITE, r(8'h01), 8'hc4);
            step("Return the actually uninitialized byte", NO_WRITE, NO_READ, 8'hxx);
        end else begin
            step("Initialize byte four", w(8'h04,8'h11,1'b1), NO_READ);
            step("Initialize byte five", w(8'h05,8'h22,1'b1), NO_READ);
            step("Initialize byte six", w(8'h06,8'h33,1'b1), NO_READ);
            step("Initialize byte seven", w(8'h07,8'h44,1'b1), NO_READ);
            step("Read the four bytes of word one", NO_WRITE, r(6'h01));
            step("Byte six aliases word one and forwards lane two", w(8'h06,8'ha5,1'b1), r(6'h01), 32'h44332211);
            step("A later write leaves the prior read result intact", w(8'h05,8'hb6,1'b1), NO_READ, 32'h44a52211);
            step("Raw address equality between byte one and word one misses", w(8'h01,8'hf2,1'b1), r(6'h01));
            step("Byte 80 hex and word zero select opposite halves", w(8'h80,8'hcd,1'b1), r(6'h00), 32'h44a5b611);
            step("An X in the byte lane selector affects only lanes zero or two", w(8'b000001x0,8'h99,1'b1), NO_READ, 32'hxxxxf2xx);
            step("Read after a write to a possible lane", NO_WRITE, r(6'h01));
            step("An unknown top address bit cannot affect other byte lanes", w(8'bx0000111,8'haa,1'b1), NO_READ, 32'h44a5b611);
            step("Read after a write to a possible word", NO_WRITE, r(6'h01));
            step("Read the independent upper-half byte", NO_WRITE, r(6'h20), 32'h44a5b611);
            step("Return the upper-half word with three unwritten bytes", NO_WRITE, NO_READ, 32'hxxxxxxcd);
        end
        $display("MIXED_WIDTH_TRACE_PASS edges=%0d", edges);
        $finish;
    end
endmodule
