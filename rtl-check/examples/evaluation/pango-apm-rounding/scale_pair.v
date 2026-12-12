(* syn_hier = "hard" *) module scale_lane #(parameter FABRIC = 0) (
    input wire clk, rst_n, en,
    input wire signed [7:0] a, b,
    output reg signed [7:0] y
);
    wire signed [15:0] product;
    generate if (FABRIC) begin : fabric
        reg signed [15:0] sum;
        wire signed [15:0] term = a;
        integer k;
        always @* begin
            sum = 0;
            for (k = 0; k < 7; k = k + 1)
                if (b[k]) sum = sum + (term <<< k);
            if (b[7]) sum = sum - (term <<< 7);
        end
        assign product = sum;
    end else begin : multiplier
        assign product = a * b;
    end endgenerate

    wire signed [8:0] whole = product >>> 7;
    wire [6:0] fraction = product[6:0];
    wire step = (fraction > 7'd64) || (fraction == 7'd64 && whole[0]);
    wire signed [8:0] rounded = whole + $signed({8'b0, step});
    always @(posedge clk) begin
        if (!rst_n) y <= 0;
        else if (en) y <= (rounded > 9'sd127) ? 8'sd127 : rounded[7:0];
    end
endmodule

(* syn_hier = "hard" *) module nested_lane #(parameter FABRIC = 0)(
    input wire clk, rst_n, en,
    input wire signed [7:0] a, b,
    output wire signed [7:0] y
);
    scale_lane #(.FABRIC(FABRIC)) u_round(clk, rst_n, en, a, b, y);
endmodule

module scale_pair (
    input wire clk, rst_n, en,
    input wire signed [7:0] a, b, c, d,
    output wire signed [7:0] left, right
);
    nested_lane #(.FABRIC(0)) preferred(clk, rst_n, en, a, b, left);
    nested_lane #(.FABRIC(1)) auxiliary(clk, rst_n, en, c, d, right);
endmodule
