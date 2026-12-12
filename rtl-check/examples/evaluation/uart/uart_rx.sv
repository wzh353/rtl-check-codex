module uart_rx (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       serial_rx,
    output logic [7:0] out_data,
    output logic       out_valid,
    output logic       frame_error
);
    typedef enum logic [2:0] { IDLE, START, DATA, STOP, WAIT_IDLE } rx_state;
    rx_state state;
    logic [2:0] cycles_left, bit_index;
    logic [7:0] shift;

    always_ff @(posedge clk) begin
        out_valid   <= 1'b0;
        frame_error <= 1'b0;
        if (!rst_n) begin
            state       <= IDLE;
            cycles_left <= 3'd0;
            bit_index   <= 3'd0;
            shift       <= 8'd0;
            out_data    <= 8'd0;
        end else if (cycles_left != 0) begin
            cycles_left <= cycles_left - 3'd1;
        end else begin
            case (state)
                IDLE: if (!serial_rx) begin
                    cycles_left <= 3'd3;
                    state <= START;
                end
                START: if (!serial_rx) begin
                    cycles_left <= 3'd7;
                    bit_index <= 3'd0;
                    state <= DATA;
                end else begin
                    state <= IDLE;
                end
                DATA: begin
                    shift[bit_index] <= serial_rx;
                    cycles_left <= 3'd7;
                    bit_index <= bit_index + 3'd1;
                    if (bit_index == 3'd7) state <= STOP;
                end
                STOP: if (serial_rx) begin
                    out_data <= shift;
                    out_valid <= 1'b1;
                    state <= IDLE;
                end else begin
                    frame_error <= 1'b1;
                    state <= WAIT_IDLE;
                end
                WAIT_IDLE: if (serial_rx) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
