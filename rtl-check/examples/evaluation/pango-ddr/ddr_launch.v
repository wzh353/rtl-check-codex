module ddr_launch (
    input wire clk, rst_n,
    output wire [1:0] led
);
    reg [2:0] count;
    always @(posedge clk) begin
        if (!rst_n) count <= 3'd0;
        else        count <= count + 3'd1;
    end

`ifdef PORTABLE_DDR
    reg [3:0] captured, queued, active;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            captured <= 4'd0;
            queued   <= 4'd0;
            active   <= 4'd0;
        end else begin
            captured <= {count[0] ^ count[2], count[1], count[2], count[0]};
            queued   <= captured;
            active   <= queued;
        end
    end
    assign led = clk ? active[1:0] : active[3:2];
`else
    GTP_ODDR_E2 #(.GRS_EN("FALSE"))
        low_pad (.Q(led[0]), .D0(count[0]), .D1(count[1]), .T(1'b0), .TQ(), .RS(!rst_n), .CLK(clk));
    GTP_ODDR_E2 #(.GRS_EN("FALSE"))
        high_pad (.Q(led[1]), .D0(count[2]), .D1(count[0] ^ count[2]), .T(1'b0), .TQ(), .RS(!rst_n), .CLK(clk));
`endif
endmodule
