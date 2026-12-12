module mixed_width_ram (
    input wire clk, wr_en, rd_en,
    input wire [7:0] wr_byte, wr_data,
    input wire [5:0] rd_word,
    output wire [31:0] rd_data
);
    wire [31:0] stored_word;
`ifdef QUARTUS_NATIVE_MIXED_WIDTH_RAM
    altsyncram #(
        .operation_mode("DUAL_PORT"),
        .intended_device_family("Cyclone IV E"),
        .ram_block_type("M9K"),
        .width_a(8), .widthad_a(8), .numwords_a(256),
        .width_b(32), .widthad_b(6), .numwords_b(64),
        .width_byteena_a(1), .width_byteena_b(1),
        .address_reg_b("CLOCK0"), .rdcontrol_reg_b("CLOCK0"),
        .outdata_reg_b("UNREGISTERED"),
        .read_during_write_mode_mixed_ports("OLD_DATA"),
        .power_up_uninitialized("TRUE")
    ) storage (
        .clock0(clk), .wren_a(wr_en), .rden_b(rd_en),
        .address_a(wr_byte), .address_b(rd_word), .data_a(wr_data), .q_b(stored_word)
    );
`else
    reg [7:0] bytes [0:255];
    reg [31:0] read_register;
    assign stored_word = read_register;
    always @(posedge clk) begin
        if (wr_en)
            bytes[wr_byte] <= wr_data;
        if (rd_en)
            read_register <= {bytes[{rd_word, 2'd3}], bytes[{rd_word, 2'd2}],
                              bytes[{rd_word, 2'd1}], bytes[{rd_word, 2'd0}]};
    end
`endif

    reg [3:0] pending_lanes;
    reg [7:0] pending_byte;
    always @(posedge clk) begin
        if (rd_en) begin
            pending_lanes <= (wr_en && wr_byte[7:2] == rd_word) ? (4'b0001 << wr_byte[1:0]) : 4'b0000;
            pending_byte <= wr_data;
        end
    end

    genvar lane;
    generate
        for (lane = 0; lane < 4; lane = lane + 1) begin : merge_byte
            assign rd_data[8*lane +: 8] = pending_lanes[lane] ? pending_byte : stored_word[8*lane +: 8];
        end
    endgenerate
endmodule
