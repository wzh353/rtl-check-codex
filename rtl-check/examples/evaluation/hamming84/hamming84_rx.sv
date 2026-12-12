module hamming84_rx(
    input wire clk, rst_n, in_valid,
    input wire [7:0] codeword,
    output reg out_valid, corrected, uncorrectable,
    output reg [3:0] data
);
    wire [2:0] syndrome = {^(codeword & 8'h1e), ^(codeword & 8'h66), ^(codeword & 8'haa)};
    wire overall_odd = ^codeword;
    wire double_error = !overall_odd && syndrome != 0;
    reg [7:0] repaired;
    always @* begin
        repaired = codeword;
        if (overall_odd && syndrome != 0)
            repaired[8-syndrome] = ~codeword[8-syndrome];
    end
    wire [3:0] decoded = {repaired[5],repaired[3:1]};
    always @(posedge clk) begin
        if (!rst_n) begin
            out_valid <= 0;
            corrected <= 0;
            uncorrectable <= 0;
        end else begin
            out_valid <= in_valid;
            corrected <= in_valid && overall_odd;
            uncorrectable <= in_valid && double_error;
            if (in_valid)
                data <= double_error ? 4'h0 : decoded;
        end
    end
endmodule
