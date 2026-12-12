module byte_lane_formal(input wire [4095:0] data, input wire [511:0] strobes,
                        input wire [8:0] sel, input wire enable,
                        output wire [7:0] byte_out, output wire strobe_out);
    byte_lane dut(.*);
    wire [7:0] reference_byte = data >> (sel * 8);
    wire reference_strobe = strobes >> sel;
    always @* begin
        selected_data: assert (byte_out == (enable ? reference_byte : 8'h00));
        selected_strobe: assert (strobe_out == (enable && reference_strobe));
        bank_boundary: cover (enable && sel==9'd256 && byte_out==8'h3c && !strobe_out);
        last_byte: cover (enable && sel==9'd511 && byte_out==8'ha5 && strobe_out);
        disabled_last: cover (!enable && sel==9'd511 && reference_byte==8'hff &&
                              reference_strobe && byte_out==0 && !strobe_out);
    end
endmodule
