module fifo_clock_formal(
    input wire wclk, rclk, rst_n, wreq, rreq,
    input wire [7:0] wdata,
    output wire wfull, rempty,
    output wire [7:0] rdata
);
    async_fifo4 dut (.*);

    reg written, popped;
    reg [1:0] read_edges;
    reg [7:0] written_data;
    wire expected_empty = read_edges != 3 || popped;

    initial begin
        start_in_reset: assume (!rst_n);
        request_during_reset: assume (wreq);
    end

    always @(posedge wclk or negedge rst_n) begin
        if (!rst_n) begin
            written <= 0;
            written_data <= 0;
        end else if (wreq && !written) begin
            written <= 1;
            written_data <= wdata;
        end
    end

    always @(posedge rclk or negedge rst_n) begin
        if (!rst_n) begin
            read_edges <= 0;
            popped <= 0;
        end else begin
            if (written && read_edges != 3) read_edges <= read_edges + 1'b1;
            if (rreq && !expected_empty) popped <= 1;
        end
    end

    always @* if (rst_n) begin
        if (written) one_write: assume (!wreq);
        if (expected_empty) wait_to_read: assume (!rreq);
        // Keep rclk low until the publication frame to expose both edge orders.
        if (!written) reader_waits: assume (!rclk);

        empty_latency: assert (rempty == expected_empty);
        one_word_never_full: assert (!wfull);
        if (popped) payload_preserved: assert (rdata == written_data);

        published_together: cover (written && read_edges == 0 && wclk && rclk);
        reader_observes_later: cover (read_edges == 1 && rclk && !wclk);
        release_after_held_reset: cover (wclk && !written && !wreq && rempty);
        word_read: cover (popped);
    end

    always @(negedge rclk) if (rst_n && written) begin
        falling_empty: assert (rempty == expected_empty);
        visible_at_fall: cover (!expected_empty);
    end

    always @(posedge wclk) if (rst_n)
        accepting_write: cover (wreq && !written);
endmodule
