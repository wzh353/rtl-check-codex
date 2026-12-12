module symmetric_fir #(parameter integer WIDTH=8) (
    input wire clk, rst, in_valid, out_ready,
    input wire signed [WIDTH-1:0] in_sample,
    output wire in_ready,
    output reg out_valid,
    output reg signed [WIDTH-1:0] out_sample
);
    localparam integer ACC = WIDTH + 5;
    localparam signed [ACC-1:0] HI = (1 << (WIDTH-1)) - 1;
    localparam signed [ACC-1:0] LO = -(1 << (WIDTH-1));
    reg signed [WIDTH-1:0] x1, x2, x3, x4, center;
    reg signed [WIDTH:0] outer_pair, inner_pair;
    reg pair_valid;

    wire advance = !out_valid || out_ready;
    assign in_ready = !rst && (!pair_valid || advance);

    // Extend before shifting. The sum of the absolute tap weights is 20.
    wire signed [ACC-1:0] middle = center;
    wire signed [ACC-1:0] inner = inner_pair;
    wire signed [ACC-1:0] outer = outer_pair;
    wire signed [ACC-1:0] numerator = (middle <<< 3) + (middle <<< 1) + (inner <<< 2) - outer;
    wire signed [ACC-1:0] base = numerator >>> 4;
    wire increment = numerator[3] && (|numerator[2:0] || base[0]);
    wire signed [ACC-1:0] rounded = base + (increment ? 1 : 0);

    always @(posedge clk) begin
        if (rst) begin
            pair_valid <= 0;
            out_valid <= 0;
            x1 <= 0;
            x2 <= 0;
            x3 <= 0;
            x4 <= 0;
        end else begin
            if (advance) begin
                out_valid <= pair_valid;
                if (pair_valid) begin
                    if (rounded > HI) out_sample <= HI[WIDTH-1:0];
                    else if (rounded < LO) out_sample <= LO[WIDTH-1:0];
                    else out_sample <= rounded[WIDTH-1:0];
                end
            end
            if (in_ready) pair_valid <= in_valid;
            if (in_valid && in_ready) begin
                outer_pair <= in_sample + x4;
                inner_pair <= x1 + x3;
                center <= x2;
                x4 <= x3;
                x3 <= x2;
                x2 <= x1;
                x1 <= in_sample;
            end
        end
    end
endmodule
