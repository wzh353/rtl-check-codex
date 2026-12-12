module divrem #(
    parameter integer WIDTH = 8
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             in_valid,
    output wire             in_ready,
    input  wire             signed_mode,
    input  wire [WIDTH-1:0] dividend,
    input  wire [WIDTH-1:0] divisor,
    output reg              out_valid,
    input  wire             out_ready,
    output reg  [WIDTH-1:0] quotient,
    output reg  [WIDTH-1:0] remainder
);
    localparam integer CW = $clog2(WIDTH);
    localparam [CW-1:0] LAST = CW'(WIDTH - 1);
    reg [CW-1:0] step;
    reg busy, negate_q, negate_r;
    reg [WIDTH-1:0] work, partial, denominator;
    wire negative_a = signed_mode && dividend[WIDTH-1];
    wire negative_b = signed_mode && divisor[WIDTH-1];
    assign in_ready = !rst && !busy && !out_valid;

    // The shifted partial remainder is bounded by the dividend prefix.
    // The extra subtraction bit records a borrow, even for large unsigned divisors.
    wire [WIDTH:0] shifted = {partial,work[WIDTH-1]};
    wire [WIDTH:0] trial = shifted - {1'b0,denominator};
    wire quotient_bit = !trial[WIDTH];
    wire [WIDTH-1:0] next_q = {work[WIDTH-2:0],quotient_bit};
    wire [WIDTH-1:0] next_r = quotient_bit ? trial[WIDTH-1:0] : shifted[WIDTH-1:0];

    always @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
            busy <= 1'b0;
            quotient <= 0;
            remainder <= 0;
        end else if (out_valid) begin
            if (out_ready)
                out_valid <= 1'b0;
        end else if (busy) begin
            work <= next_q;
            partial <= next_r;
            if (step == LAST) begin
                busy <= 1'b0;
                out_valid <= 1'b1;
                quotient <= negate_q ? -next_q : next_q;
                remainder <= negate_r ? -next_r : next_r;
            end else begin
                step <= step + 1'b1;
            end
        end else if (in_valid && in_ready) begin
            busy <= 1'b1;
            step <= 0;
            partial <= 0;
            work <= negative_a ? -dividend : dividend;
            denominator <= negative_b ? -divisor : divisor;
            // Subtracting zero sets every quotient bit. Keep that bit pattern.
            negate_q <= (negative_a ^ negative_b) && (divisor != 0);
            negate_r <= negative_a;
        end
    end
endmodule
