module split(input wire clk, arst_n,
             input wire [1:0] data, output reg [1:0] capture,
             output reg release_a, release_b);
    reg first;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) first <= 1'b0;
        else first <= 1'b1;
    end
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) release_a <= 1'b0;
        else release_a <= first;
    end
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) release_b <= 1'b0;
        else release_b <= first;
    end
    always @(posedge clk or negedge release_a) begin
        if (!release_a) capture[0] <= 1'b0;
        else capture[0] <= data[0];
    end
    always @(posedge clk or negedge release_b) begin
        if (!release_b) capture[1] <= 1'b0;
        else capture[1] <= data[1];
    end
endmodule
