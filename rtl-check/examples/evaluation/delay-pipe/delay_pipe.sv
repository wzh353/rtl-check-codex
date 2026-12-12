module delay_pipe (
    input  wire       clk, rst_n, in_valid,
    input  wire [3:0] in_data,
    output wire       out_valid,
    output wire [3:0] out_data
);
    localparam [4:0] STORE_XOR = 5'b00000;
    reg [4:0] first = STORE_XOR, second = STORE_XOR;

    always @(posedge clk) begin
        if (!rst_n) begin
            first <= STORE_XOR;
            second <= STORE_XOR;
        end else begin
            first <= {in_valid, in_data} ^ STORE_XOR;
            second <= first;
        end
    end

    assign {out_valid, out_data} = second ^ STORE_XOR;
endmodule
