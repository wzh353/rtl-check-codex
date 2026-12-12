module output_counter (
    input wire clk,
    input wire rst_n,
    output wire [2:0] led
);
    reg [1:0] reset_sync;
    reg [2:0] count;
    wire [2:0] next_count = count + 3'd1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) reset_sync <= 2'b00;
        else        reset_sync <= {reset_sync[0], 1'b1};
    end

    always @(posedge clk) begin
        if (!reset_sync[1]) count <= 3'd0;
        else                count <= next_count;
    end

    assign led = count;
endmodule
