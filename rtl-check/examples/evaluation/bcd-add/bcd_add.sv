module bcd_add(input [7:0] a, b, input carry_in, output [7:0] sum, output carry_out);
    wire [4:0] low_raw = {1'b0,a[3:0]} + {1'b0,b[3:0]} + {4'b0,carry_in};
    wire low_adjust = (low_raw >= 5'd10);
    wire [4:0] low_bcd = low_raw + (low_adjust ? 5'd6 : 5'd0);
    wire [4:0] high_raw = {1'b0,a[7:4]} + {1'b0,b[7:4]} + {4'b0,low_adjust};
    wire high_adjust = (high_raw >= 5'd10);
    wire [4:0] high_bcd = high_raw + (high_adjust ? 5'd6 : 5'd0);
    assign sum = {high_bcd[3:0],low_bcd[3:0]};
    assign carry_out = high_adjust;
endmodule
