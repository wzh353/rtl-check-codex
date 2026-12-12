module phase_vector #(
    parameter integer WIDTH = 8
) (
    input  wire                    clk,
    input  wire                    rst,
    input  wire                    in_valid,
    output wire                    in_ready,
    input  wire signed [WIDTH-1:0] x_in,
    input  wire signed [WIDTH-1:0] y_in,
    output reg                     out_valid,
    input  wire                    out_ready,
    output reg signed [11:0]       phase,
    output reg                     defined_out
);

    // Two guard bits cover the input diagonal and the CORDIC gain.
    localparam integer FRAC = 20;
    localparam integer VW = WIDTH + FRAC + 2;
    localparam signed [24:0] HALF_TURN = 25'sd8388608;

    // The angle accumulator has 2^24 units per turn, plus a sign bit.
    // Each constant rounds atan(2^-i) in these units.
    function automatic signed [24:0] atan_step(input [3:0] i);
        begin
            case (i)
                4'd0:  atan_step = 25'sd2097152;
                4'd1:  atan_step = 25'sd1238021;
                4'd2:  atan_step = 25'sd654136;
                4'd3:  atan_step = 25'sd332050;
                4'd4:  atan_step = 25'sd166669;
                4'd5:  atan_step = 25'sd83416;
                4'd6:  atan_step = 25'sd41718;
                4'd7:  atan_step = 25'sd20860;
                4'd8:  atan_step = 25'sd10430;
                4'd9:  atan_step = 25'sd5215;
                4'd10: atan_step = 25'sd2608;
                4'd11: atan_step = 25'sd1304;
                4'd12: atan_step = 25'sd652;
                4'd13: atan_step = 25'sd326;
                4'd14: atan_step = 25'sd163;
                4'd15: atan_step = 25'sd81;
                default: atan_step = 25'sd0;
            endcase
        end
    endfunction

    reg busy, nonzero;
    reg [3:0] iteration;
    reg signed [VW-1:0] vx, vy;
    reg signed [24:0] angle;

    assign in_ready = !rst && !busy && !out_valid;

    // Widen before the half-turn so the most negative input can be negated.
    wire signed [VW-1:0] x_ext = {{2{x_in[WIDTH-1]}}, x_in, {FRAC{1'b0}}};
    wire signed [VW-1:0] y_ext = {{2{y_in[WIDTH-1]}}, y_in, {FRAC{1'b0}}};
    wire left = x_in[WIDTH-1];
    wire signed [VW-1:0] x_shift = vx >>> iteration;
    wire signed [VW-1:0] y_shift = vy >>> iteration;
    wire signed [24:0] step_angle = atan_step(iteration);
    wire signed [24:0] next_angle = (vy == 0) ? angle :
                                    (vy < 0) ? angle - step_angle : angle + step_angle;

    // Add half an output code before discarding 12 fractional bits.
    // Dropping the guard bit wraps +pi to the signed code -2048.
    wire signed [24:0] rounded = next_angle + 25'sd2048;

    always @(posedge clk) begin
        if (rst) begin
            busy        <= 1'b0;
            out_valid   <= 1'b0;
            phase       <= 12'sd0;
            defined_out <= 1'b0;
        end else if (out_valid) begin
            if (out_ready)
                out_valid <= 1'b0;
        end else if (busy) begin
            // A zero residual needs no more rotation but keeps the same latency.
            if (vy != 0) begin
                vx <= (vy < 0) ? vx - y_shift : vx + y_shift;
                vy <= (vy < 0) ? vy + x_shift : vy - x_shift;
            end
            angle <= next_angle;
            if (iteration == 4'd15) begin
                busy        <= 1'b0;
                out_valid   <= 1'b1;
                phase       <= rounded[23:12];
                defined_out <= nonzero;
            end else begin
                iteration <= iteration + 4'd1;
            end
        end else if (in_valid && in_ready) begin
            busy      <= 1'b1;
            iteration <= 4'd0;
            nonzero   <= (x_in != 0) || (y_in != 0);
            vx        <= left ? -x_ext : x_ext;
            vy        <= left ? -y_ext : y_ext;
            angle     <= left ? (y_in[WIDTH-1] ? -HALF_TURN : HALF_TURN) : 25'sd0;
        end
    end
endmodule
