// Run with prove-wait.py. Yosys exposes four state signals as extra outputs.
module wait_proof(
    input wire clk, rst, in_valid, out_ready, input wire [7:0] in_byte,
    output wire in_ready, out_valid, output wire [7:0] out_byte,
    output wire [1:0] state, output wire [4:0] pos, output wire mode,
    output wire [127:0] frame,
    output wire rx_hold, tx_hold, reset_ok, protocol_ok, legal,
    output reg was_gap, was_stall, was_reset, was_correct
);
    localparam RX=2'd0, TX=2'd3;
    stream_divrem dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_ready(in_ready),
        .in_byte(in_byte), .out_ready(out_ready), .out_valid(out_valid), .out_byte(out_byte),
        .state(state), .pos(pos), .mode(mode), .frame(frame));

    // Step 1 is arbitrary. At step 2 these registers refer to the preceding edge.
    reg [135:0] saved;
    reg [7:0] saved_byte;
    always @(posedge clk) begin
        saved <= {state, pos, mode, frame};
        saved_byte <= out_byte;
        was_gap <= !rst && state == RX && !in_valid;
        was_stall <= !rst && state == TX && !out_ready;
        was_reset <= rst;
        was_correct <= protocol_ok;
    end
    wire held = saved == {state, pos, mode, frame};
    assign rx_hold = !was_gap || (held && (rst || (in_ready && !out_valid)));
    assign tx_hold = !was_stall || (held && (rst || (out_valid && !in_ready && out_byte == saved_byte)));
    assign reset_ok = !was_reset || (state == RX && pos == 0);
    assign protocol_ok = in_ready == (!rst && state == RX) &&
                         out_valid == (!rst && state == TX) &&
                         (!out_valid || out_byte == frame[7:0]);
    // A candidate overapproximation. The script proves the base and step
    // independently before drawing conclusions from this range.
    assign legal = state == RX ? pos <= 16 : state == TX ? pos <= 15 : pos == 0;
endmodule
