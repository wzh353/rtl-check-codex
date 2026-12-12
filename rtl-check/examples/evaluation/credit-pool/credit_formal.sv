module credit_formal (
    input wire clk, rst, take, give,
    output wire take_ok, give_ok,
    output wire [1:0] free_slots, used_slots
);
    credit_pool dut(.*);
    reg started = 0;
    reg [1:0] owed;
    wire grant = take && owed < 3;
    wire release_credit = give && owed > 0;
    always @(posedge clk) begin
        started <= 1;
        if (rst) owed <= 0;
        else case ({grant, release_credit})
            2'b10: owed <= owed + 1'b1;
            2'b01: owed <= owed - 1'b1;
            default: owed <= owed;
        endcase
    end
    always @* begin
        if (!started) assume (rst);
        if (started) begin
            at_least_one_credit: assert (free_slots != 0 || used_slots != 0);
`ifndef CREDIT_WEAK
            conserved: assert ({1'b0, free_slots} + {1'b0, used_slots} == 3'd3);
            owners: assert (used_slots == owed);
            decisions: assert (take_ok == grant && give_ok == release_credit);
`endif
            first_grant: cover (!rst && take_ok);
            empty_return: cover (!rst && give && !give_ok);
        end
    end
endmodule
