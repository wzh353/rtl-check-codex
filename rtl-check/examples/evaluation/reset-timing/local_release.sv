module local_release (
    input wire clk, arst_n,
    input wire [1:0] data,
    output reg release_n,
    output reg [1:0] capture
);
    reg meta;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) {release_n, meta} <= 2'b00;
        else         {release_n, meta} <= {meta, 1'b1};
    end

    always @(posedge clk or negedge release_n) begin
        if (!release_n) capture <= 2'b00;
        else            capture <= data;
    end
endmodule
