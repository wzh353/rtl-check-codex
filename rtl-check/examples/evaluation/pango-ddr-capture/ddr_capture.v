module ddr_capture (
    input wire clk, rst_n, data_in,
    output reg [1:0] captured
);
    wire [1:0] pair;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) captured <= 2'b00;
        else captured <= pair;
    end

`ifdef PORTABLE_DDR
    reg sampled_rise, sampled_fall;
    reg [1:0] paired_edges;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sampled_rise <= 1'b0;
            paired_edges <= 2'b00;
        end else begin
            sampled_rise <= data_in;
            paired_edges <= {sampled_fall, sampled_rise};
        end
    end
    always @(negedge clk or negedge rst_n) begin
        if (!rst_n) sampled_fall <= 1'b0;
        else sampled_fall <= data_in;
    end
    assign pair = paired_edges;
`else
    wire sample_pin;
    GTP_IODELAY #(.DELAY_STEP(7'd8), .DELAY_DEPTH(4)) input_delay (
        .DELAY_OB(), .DO(sample_pin), .DI(data_in),
        .DIRECTION(1'b0), .MOVE(1'b0), .LOAD_N(1'b1)
    );
    GTP_IDDR_E2 #(.GRS_EN("FALSE")) input_pair (
        .Q0(pair[0]), .Q1(pair[1]), .D(sample_pin), .RS(!rst_n), .CLK(clk)
    );
`endif
endmodule
