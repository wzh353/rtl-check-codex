module gray_ptr(
    input wire wclk, rclk, rst_n, advance,
    output reg [2:0] launched, observed
);
    reg [2:0] binary, first;
    wire [2:0] next_binary = binary + 3'd1;
    wire [2:0] encoded = next_binary ^ (next_binary >> 1);
    always @(posedge wclk or negedge rst_n) begin
        if (!rst_n) begin binary<=0; launched<=0; end
        else if (advance) begin binary<=next_binary; launched<=encoded; end
    end
    always @(posedge rclk or negedge rst_n) begin
        if (!rst_n) begin first<=0; observed<=0; end
        else begin first<=launched; observed<=first; end
    end
endmodule
