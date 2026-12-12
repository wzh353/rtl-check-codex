`timescale 1ns/1ps
module baser_block_sync #(
    parameter int BLOCK_WINDOW = 64,
    parameter int INVALID_LIMIT = 16,
    parameter int SLIP_SETTLE = 2
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       rx_valid,
    input  logic [1:0] rx_header,
    input  logic       slip_ready,
    output logic       slip_valid,
    output logic       block_lock,
    output logic       block_valid
);
    localparam int SAMPLE_BITS = $clog2(BLOCK_WINDOW);
    localparam int ERROR_BITS = INVALID_LIMIT > 1 ? $clog2(INVALID_LIMIT) : 1;
    localparam int WAIT_BITS = SLIP_SETTLE > 0 ? $clog2(SLIP_SETTLE+1) : 1;
    typedef enum logic [1:0] { SEARCH, SLIDE, SETTLE, TRACK } phase_t;
    phase_t phase;
    logic [SAMPLE_BITS-1:0] sample_count;
    logic [ERROR_BITS-1:0] invalid_count;
    logic [WAIT_BITS-1:0] clocks_left;
    logic header_good;

    always_comb begin
        case (rx_header)
            2'b01, 2'b10: header_good = 1;
            default: header_good = 0;
        endcase
    end

    assign slip_valid = rst_n && phase == SLIDE;
    assign block_lock = rst_n && phase == TRACK;
    assign block_valid = block_lock && rx_valid && header_good;

    always @(posedge clk) begin
        if (!rst_n) begin
            phase <= SEARCH;
            sample_count <= 0;
            invalid_count <= 0;
            clocks_left <= 0;
        end else begin
            case (phase)
                SEARCH: if (rx_valid) begin
                    if (!header_good) begin
                        phase <= SLIDE;
                        sample_count <= 0;
                    end else if (sample_count == SAMPLE_BITS'(BLOCK_WINDOW-1)) begin
                        phase <= TRACK;
                        sample_count <= 0;
                        invalid_count <= 0;
                    end else begin
                        sample_count <= sample_count + 1'b1;
                    end
                end
                SLIDE: if (slip_ready) begin
                    phase <= SLIP_SETTLE == 0 ? SEARCH : SETTLE;
                    clocks_left <= WAIT_BITS'(SLIP_SETTLE);
                end
                SETTLE: begin
                    clocks_left <= clocks_left - 1'b1;
                    if (clocks_left == WAIT_BITS'(1))
                        phase <= SEARCH;
                end
                TRACK: if (rx_valid) begin
                    if (!header_good && invalid_count == ERROR_BITS'(INVALID_LIMIT-1)) begin
                        phase <= SLIDE;
                        sample_count <= 0;
                        invalid_count <= 0;
                    end else if (sample_count == SAMPLE_BITS'(BLOCK_WINDOW-1)) begin
                        sample_count <= 0;
                        invalid_count <= 0;
                    end else begin
                        sample_count <= sample_count + 1'b1;
                        if (!header_good)
                            invalid_count <= invalid_count + 1'b1;
                    end
                end
                default: phase <= SEARCH;
            endcase
        end
    end
endmodule
