module initiative_formal(
    input wire clk, rst_n, in_valid, in_last, out_ready,
    input wire [7:0] in_data,
    output wire in_ready, out_valid, out_last,
    output wire [7:0] out_data
);
    elastic_stage dut(.*);
    reg seen=0, previous_reset_n, accepted, was_stalled, stalled_twice;
    reg accepted_while_closed, source_stalled;
    reg [8:0] previous_input, previous_output;

    always @(posedge clk) begin
        seen <= 1;
        previous_reset_n <= rst_n;
        accepted <= rst_n && in_valid && in_ready;
        accepted_while_closed <= rst_n && !out_valid && in_valid && in_ready && !out_ready;
        was_stalled <= rst_n && out_valid && !out_ready;
        stalled_twice <= was_stalled && rst_n && out_valid && !out_ready;
        source_stalled <= rst_n && in_valid && !in_ready;
        previous_input <= {in_last,in_data};
        previous_output <= {out_last,out_data};
    end

    always @* begin
        if (!seen) assume (!rst_n);
        if (seen && rst_n && source_stalled) assume (in_valid && {in_last,in_data}==previous_input);
        if (seen && !previous_reset_n) reset_clears: assert (!out_valid);
        if (seen && rst_n && accepted) offer_due: assert (out_valid && {out_last,out_data}==previous_input);
        if (seen && rst_n && was_stalled) hold_offer: assert (out_valid && {out_last,out_data}==previous_output);
        if (seen && rst_n && accepted_while_closed)
            valid_before_ready: cover (out_valid && !out_ready);
        if (seen && rst_n && previous_reset_n && stalled_twice)
            delivery_after_two_stalls: cover (out_valid && out_ready);
    end
endmodule
