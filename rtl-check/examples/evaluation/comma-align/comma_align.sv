module comma_align (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        rx_valid,
    input  logic [9:0]  rx_raw,
    output logic        locked,
    output wire  [3:0]  align_phase,
    output logic        aligned_valid,
    output logic [9:0]  aligned_word
);
    localparam logic [9:0] COMMA_A = 10'b0101111100;
    localparam logic [9:0] COMMA_B = 10'b1010000011;

    logic [9:0] previous_raw;
    logic have_previous, pending;
    logic [3:0] phase;
    wire [19:0] window = {rx_raw, previous_raw};
    logic found_comma, multiple_commas;
    logic [3:0] candidate;

    assign align_phase = locked ? phase : 4'd0;

    always @* begin
        found_comma = 1'b0;
        multiple_commas = 1'b0;
        candidate = 4'd0;
        for (integer offset = 0; offset < 10; offset++) begin
            if (window[offset +: 10] == COMMA_A || window[offset +: 10] == COMMA_B) begin
                multiple_commas = found_comma;
                found_comma = 1'b1;
                candidate = 4'(offset);
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            previous_raw <= 10'd0;
            have_previous <= 1'b0;
            pending <= 1'b0;
            phase <= 4'd0;
            locked <= 1'b0;
            aligned_valid <= 1'b0;
            aligned_word <= 10'd0;
        end else begin
            aligned_valid <= 1'b0;
            if (rx_valid) begin
                previous_raw <= rx_raw;
                have_previous <= 1'b1;
                if (have_previous) begin
                    if (locked) begin
                        aligned_word <= window[{1'b0, phase} +: 10];
                        aligned_valid <= 1'b1;
                    end else if (found_comma && !multiple_commas) begin
                        if (pending && phase == candidate) begin
                            locked <= 1'b1;
                            aligned_word <= window[{1'b0, candidate} +: 10];
                            aligned_valid <= 1'b1;
                        end
                        phase <= candidate;
                        pending <= 1'b1;
                    end else begin
                        pending <= 1'b0;
                    end
                end
            end
        end
    end
endmodule
