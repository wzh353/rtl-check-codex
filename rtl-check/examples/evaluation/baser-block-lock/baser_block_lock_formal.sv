module baser_block_lock_formal(
    input wire clk, rst_n, rx_valid, slip_ready,
    input wire [1:0] rx_header,
    output wire slip_valid, block_lock, block_valid
);
    baser_block_sync #(.BLOCK_WINDOW(4),.INVALID_LIMIT(2),.SLIP_SETTLE(1)) dut(.*);
    wire legal = rx_header == 2'b01 || rx_header == 2'b10;
    reg started=0;
    reg reference_lock, reference_slip, guard_clock;
    reg [3:0] acquired, slots, bad_headers;
    reg saw_tail_loss, accepted_after_loss;
    wire [3:0] next_slots = {slots[2:0],1'b1};
    wire [3:0] next_bad = {bad_headers[2:0],!legal};
    wire loss = $countones(next_bad) >= 2;

    always @(posedge clk) begin
        started <= 1;
        if (!rst_n) begin
            reference_lock <= 0;
            reference_slip <= 0;
            guard_clock <= 0;
            acquired <= 0;
            slots <= 0;
            bad_headers <= 0;
            saw_tail_loss <= 0;
            accepted_after_loss <= 0;
        end else if (reference_slip) begin
            if (slip_ready) begin
                reference_slip <= 0;
                guard_clock <= 1;
                if (saw_tail_loss) accepted_after_loss <= 1;
            end
        end else if (guard_clock) begin
            guard_clock <= 0;
        end else if (rx_valid && !reference_lock) begin
            if (legal) begin
                acquired <= {acquired[2:0],1'b1};
                if (&acquired[2:0]) begin
                    reference_lock <= 1;
                    slots <= 0;
                    bad_headers <= 0;
                end
            end else begin
                acquired <= 0;
                reference_slip <= 1;
            end
        end else if (rx_valid) begin
            if (loss) begin
                reference_lock <= 0;
                reference_slip <= 1;
                acquired <= 0;
                if (&next_slots) saw_tail_loss <= 1;
            end else begin
                slots <= (&next_slots) ? 4'b0 : next_slots;
                bad_headers <= (&next_slots) ? 4'b0 : next_bad;
            end
        end
    end

    always @* begin
        if (!started) assume (!rst_n);
        if (started) begin
            correct_lock: assert (block_lock == (rst_n && reference_lock));
            correct_slide: assert (slip_valid == (rst_n && reference_slip));
            correct_delivery: assert (block_valid == (rst_n && reference_lock && rx_valid && legal));
            initial_lock: cover (rst_n && block_lock && !saw_tail_loss);
            boundary_slip: cover (rst_n && saw_tail_loss && slip_valid && !block_lock);
            relock_after_tail: cover (rst_n && accepted_after_loss && block_lock && block_valid);
        end
    end
endmodule
