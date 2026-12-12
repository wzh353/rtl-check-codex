module stream_divrem (
    input wire clk, rst, in_valid,
    output wire in_ready,
    input wire [7:0] in_byte,
    output wire out_valid,
    input wire out_ready,
    output wire [7:0] out_byte
);
    localparam [1:0] RX=2'd0, START=2'd1, WAIT_RESULT=2'd2, TX=2'd3;
    reg [1:0] state;
    reg [4:0] pos;
    reg mode;
    // Each little-endian input byte enters at the high end.
    // The same register holds the response until its last transfer.
    reg [127:0] frame;
    wire core_ready, core_valid;
    wire [63:0] q, r;

    assign in_ready = !rst && state == RX;
    assign out_valid = !rst && state == TX;
    assign out_byte = frame[7:0];

    divrem #(.WIDTH(64)) core (
        .clk(clk), .rst(rst), .in_valid(state == START), .in_ready(core_ready),
        .signed_mode(mode), .dividend(frame[63:0]), .divisor(frame[127:64]),
        .out_valid(core_valid), .out_ready(state == WAIT_RESULT),
        .quotient(q), .remainder(r)
    );

    always @(posedge clk) begin
        if (rst) begin
            state <= RX;
            pos <= 0;
        end else case (state)
            RX: if (in_valid) begin
                if (pos == 0)
                    mode <= in_byte[0];
                else
                    frame <= {in_byte, frame[127:8]};
                if (pos == 16) begin
                    pos <= 0;
                    state <= START;
                end else pos <= pos + 1'b1;
            end
            START: if (core_ready) state <= WAIT_RESULT;
            WAIT_RESULT: if (core_valid) begin
                frame <= {r, q};
                state <= TX;
            end
            TX: if (out_ready) begin
                frame <= {8'd0, frame[127:8]};
                if (pos == 15) begin
                    pos <= 0;
                    state <= RX;
                end else pos <= pos + 1'b1;
            end
        endcase
    end
endmodule
