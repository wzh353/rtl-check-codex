module snapshot_formal (
    input wire push_clk,
    input wire pop_clk,
    input wire [7:0] payload,
    output wire [7:0] pushed,
    output wire [7:0] popped,
    output reg [7:0] staged_payload = 0
);
    (* gclk *) reg formal_timestep;
    reg have_previous = 0;
    snapshot dut(push_clk, pop_clk, staged_payload, pushed, popped);

    initial initial_payload: assume(payload == 8'hA5);

    always @(posedge formal_timestep) have_previous <= 1;

    always @($global_clock) begin
        staged_payload <= payload;
        if (have_previous) begin
            changing_payload: assume(payload != $past(payload));
            stage_keeps_previous: assert(staged_payload == $past(payload));
            push_sample: assert(pushed == ((!$past(push_clk) && push_clk)
                                ? $past(staged_payload) : $past(pushed)));
            pop_sample: assert(popped == (($past(pop_clk) && !pop_clk)
                               ? $past(staged_payload) : $past(popped)));
            shared_edges: cover(!$past(push_clk) && push_clk && $past(pop_clk) && !pop_clk &&
                                staged_payload != $past(staged_payload) &&
                                pushed == $past(staged_payload) && popped == $past(staged_payload));
            hold_clocks: cover(push_clk == $past(push_clk) && pop_clk == $past(pop_clk) &&
                               staged_payload != $past(staged_payload));
        end
    end

    always @(negedge pop_clk) falling_sample: cover(staged_payload == 8'h00);
endmodule
