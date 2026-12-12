module i2s_rx #(
    parameter integer WORD_BITS = 24,
    parameter integer SLOT_BITS = 32
) (
    input  wire                 bclk, rst_n, ws, sd,
    output reg                  word_valid, sample_channel,
    output reg  [WORD_BITS-1:0] sample
);
    reg have_ws, previous_ws, aligned;
    reg [$clog2(SLOT_BITS+1)-1:0] bit_count;
    reg [SLOT_BITS-1:0] shift;
    wire [SLOT_BITS-1:0] next_slot = {shift[SLOT_BITS-2:0], sd};

    always @(posedge bclk) begin
        if (!rst_n) begin
            have_ws <= 0;
            previous_ws <= 0;
            aligned <= 0;
            bit_count <= 0;
            shift <= 0;
            sample <= 0;
            sample_channel <= 0;
            word_valid <= 0;
        end else begin
            word_valid <= 0;
            shift <= next_slot;
            have_ws <= 1;
            previous_ws <= ws;
            if (have_ws && ws != previous_ws) begin
                // SD on this edge is the final bit of the preceding slot.
                if (aligned && bit_count == SLOT_BITS-1) begin
                    sample <= next_slot[SLOT_BITS-1 -: WORD_BITS];
                    sample_channel <= previous_ws;
                    word_valid <= 1;
                end
                aligned <= 1;
                bit_count <= 0;
            end else if (aligned && bit_count < SLOT_BITS) begin
                bit_count <= bit_count + 1'b1;
            end
        end
    end
endmodule
