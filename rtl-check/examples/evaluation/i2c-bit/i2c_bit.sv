module i2c_bit (
    input  logic clk, rst_n,
    input  logic req_valid, tx_bit,
    output logic req_ready,
    output logic bit_valid, sampled_sda, arbitration_lost,
    inout  wire  scl, sda
);
    typedef enum logic [1:0] { IDLE, SETUP, WAIT_HIGH, HOLD_LOW } state_t;
    state_t state;
    logic tx_q;
    wire sda_driver = (state != IDLE && !tx_q) ? 1'b0 : 1'bz;

    assign scl = state == WAIT_HIGH ? 1'bz : 1'b0;
    assign sda = sda_driver;
    assign req_ready = state == IDLE;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            tx_q <= 1'b1;
            bit_valid <= 1'b0;
            sampled_sda <= 1'b0;
            arbitration_lost <= 1'b0;
        end else begin
            bit_valid <= 1'b0;
            case (state)
                IDLE: if (req_valid) begin
                    tx_q <= tx_bit;
                    state <= SETUP;
                end
                SETUP: state <= WAIT_HIGH;
                WAIT_HIGH: if (scl) begin
                    sampled_sda <= sda;
                    arbitration_lost <= tx_q && !sda;
                    bit_valid <= 1'b1;
                    state <= HOLD_LOW;
                end
                HOLD_LOW: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
