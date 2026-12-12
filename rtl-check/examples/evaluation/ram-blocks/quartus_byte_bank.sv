module byte_bank (
    input wire clk, rd_en,
    input wire [7:0] wr_addr, rd_addr,
    input wire [15:0] wr_data,
    input wire [1:0] wr_mask,
    output logic [15:0] rd_data
);
`ifdef QUARTUS_NATIVE_RAM
    altsyncram #(
        .operation_mode("DUAL_PORT"),
        .intended_device_family("Cyclone IV E"),
        .ram_block_type("M9K"),
        .width_a(16), .widthad_a(8), .numwords_a(256),
        .width_b(16), .widthad_b(8), .numwords_b(256),
        .width_byteena_a(2), .width_byteena_b(1), .byte_size(8),
        .address_reg_b("CLOCK0"), .rdcontrol_reg_b("CLOCK0"),
        .outdata_reg_b("UNREGISTERED"),
        .read_during_write_mode_mixed_ports("OLD_DATA"),
        .power_up_uninitialized("TRUE")
    ) storage (
        .clock0(clk),
        .wren_a(|wr_mask), .rden_b(rd_en),
        .address_a(wr_addr), .address_b(rd_addr),
        .data_a(wr_data), .byteena_a(wr_mask),
        .q_b(rd_data)
    );
`else
    (* ramstyle = "M9K" *) reg [1:0][7:0] mem [0:255];
    always @(posedge clk) begin
        if (wr_mask[0]) mem[wr_addr][0] <= wr_data[7:0];
        if (wr_mask[1]) mem[wr_addr][1] <= wr_data[15:8];
        if (rd_en) rd_data <= mem[rd_addr];
    end
`endif
endmodule
