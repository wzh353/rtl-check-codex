module rounding_stage #(
    parameter integer INPUT_WIDTH = 10,
    parameter integer OUTPUT_WIDTH = 6,
    parameter integer SHIFT = 2
) (
    input  logic clk, rst_n,
    input  logic in_valid,
    output logic in_ready,
    input  logic signed [INPUT_WIDTH-1:0] in_data,
    output logic out_valid,
    input  logic out_ready,
    output logic signed [OUTPUT_WIDTH-1:0] out_data
);
    localparam logic [INPUT_WIDTH:0] ONE = 1;
    localparam logic [INPUT_WIDTH:0] HALF = SHIFT == 0 ? '0 : ONE << (SHIFT - 1);
    localparam logic signed [INPUT_WIDTH:0] LIMIT_HIGH = $signed((ONE << (OUTPUT_WIDTH - 1)) - ONE);
    localparam logic signed [INPUT_WIDTH:0] LIMIT_LOW = -$signed(ONE << (OUTPUT_WIDTH - 1));

    wire signed [INPUT_WIDTH:0] extended = {in_data[INPUT_WIDTH-1], in_data};
    wire [INPUT_WIDTH:0] magnitude = extended[INPUT_WIDTH] ? $unsigned(-extended) : $unsigned(extended);
    wire [INPUT_WIDTH:0] rounded_magnitude = (magnitude + HALF) >> SHIFT;
    wire signed [INPUT_WIDTH:0] rounded = extended[INPUT_WIDTH] ? -$signed(rounded_magnitude) : $signed(rounded_magnitude);
    wire signed [OUTPUT_WIDTH-1:0] quantized = rounded > LIMIT_HIGH ? LIMIT_HIGH[OUTPUT_WIDTH-1:0] :
                                             rounded < LIMIT_LOW  ? LIMIT_LOW[OUTPUT_WIDTH-1:0] :
                                                                    rounded[OUTPUT_WIDTH-1:0];

    assign in_ready = !out_valid || out_ready;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            out_data <= '0;
        end else if (in_ready) begin
            out_valid <= in_valid;
            if (in_valid) out_data <= quantized;
        end
    end
endmodule
