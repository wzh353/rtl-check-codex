`timescale 1ns/1ps

module credit_stress_tb;
    localparam integer SAMPLE_COUNT = 4096;

    logic clk = 0;
    logic rst = 0;
    logic take = 0;
    logic give = 0;
    wire take_ok, give_ok;
    wire [1:0] free_slots, used_slots;

    credit_pool dut (.*);
    always #5 clk = ~clk;

    integer checked = 0;
    integer expected_used = 0;
    integer seed, sample_index;
    logic [15:0] stimulus_state;

    task automatic step(input bit reset_now, input bit want_take, input bit want_give);
        bit accepted, returned;
        logic [1:0] expected_free;
        logic [3:0] expected;
        if (reset_now)
            expected_used = 0;
        else begin
            accepted = want_take && expected_used < 3;
            returned = want_give && expected_used > 0;
            expected_used = expected_used + accepted - returned;
        end
        expected_free = 2'd3 - expected_used[1:0];
        expected = {expected_free, expected_used[1:0]};
        checked = checked + 1;
        @(negedge clk);
        rst = reset_now;
        take = want_take;
        give = want_give;
        @(posedge clk);
        #1;
        if ({free_slots, used_slots} !== expected)
            $fatal(1, "Credit sample=%0d rst=%b take=%b give=%b expected free=%0d used=%0d actual free=%0d used=%0d",
                   checked, rst, take, give, expected[3:2], expected[1:0], free_slots, used_slots);
    endtask

    initial begin
        if (!$value$plusargs("seed=%d", seed) || seed < 1 || seed > 65535)
            $fatal(1, "Supply +seed between 1 and 65535.");
        stimulus_state = seed[15:0];

        step(1, 0, 0);
        step(0, 1, 0);
        step(0, 1, 0);
        step(0, 1, 0);
        step(0, 1, 0);
        step(0, 1, 1);
        step(0, 1, 1);
        for (sample_index = 7; sample_index < SAMPLE_COUNT; sample_index = sample_index + 1) begin
            stimulus_state = {stimulus_state[14:0],
                stimulus_state[15] ^ stimulus_state[13] ^ stimulus_state[12] ^ stimulus_state[10]};
            step(stimulus_state[7:3] == 0, stimulus_state[1], stimulus_state[0]);
        end
        $display("CREDIT_STRESS_CHECKED %0d SEED %0d", checked, seed);
        $display("CREDIT_STRESS_PASS");
        $finish;
    end
endmodule
