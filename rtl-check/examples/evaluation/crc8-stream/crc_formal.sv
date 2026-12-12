module crc_formal(input wire clk,rst_n,start,enable,input wire [7:0] data,output wire [7:0] crc);
    crc8_stream dut(.*);
    reg seen=0;
    reg [7:0] model;
    reg after_gap=0;
    reg [15:0] dividend;
    integer bit_number;
    always @* begin
        dividend = {(start ? 8'h00 : model) ^ data, 8'h00};
        for (bit_number=15; bit_number>=8; bit_number=bit_number-1)
            if (dividend[bit_number])
                dividend = dividend ^ (16'h0107 << (bit_number-8));
    end
    always @(posedge clk) begin
        if (!seen) initial_reset: assume(!rst_n);
        if (seen) begin
            specified_remainder: assert(crc==model);
            seeded_restart: cover($past(rst_n && start && enable && crc!=0) && crc==8'h07);
            resumed_stream: cover(after_gap && $past(rst_n && enable && !start) && crc==8'hf4);
        end
        seen<=1;
        after_gap<=rst_n && !start && !enable && crc!=0 || (after_gap && rst_n && !start);
        if (!rst_n) model<=0;
        else if (enable) model<=dividend[7:0];
        else if (start) model<=0;
    end
endmodule
