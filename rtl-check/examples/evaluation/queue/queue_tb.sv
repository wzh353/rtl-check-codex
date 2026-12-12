`timescale 1ns/1ps

module queue_tb #(
    parameter integer DEPTH = 4,
    parameter integer DATA_WIDTH = 8,
    parameter integer CHECK_FULL = 0
) ();
    logic clk = 0, rst_n = 0;
    logic in_valid = 0, in_last = 0, out_ready = 1;
    logic [DATA_WIDTH-1:0] in_data = '0;
    wire in_ready, out_valid, out_last;
    wire [DATA_WIDTH-1:0] out_data;

    stream_queue #(.DEPTH(DEPTH), .DATA_WIDTH(DATA_WIDTH)) dut (.*);
    always #5 clk = ~clk;

    // A shift register models the ordering without reference to the design pointers.
    logic [DATA_WIDTH:0] reference_words [0:DEPTH-1];
    integer fill = 0, full_turns = 0, stalled = 0, cycles = 0;
    integer seed = 0;
    logic [31:0] random_state;
    logic pending = 0, accepted;
    logic [DATA_WIDTH:0] pending_word;

    task automatic check_cycle(input bit valid, input logic [DATA_WIDTH:0] word,
                               input bit ready, input string scenario);
        bit expected_valid, expected_ready, consumed;
        @(negedge clk);
        in_valid = valid;
        {in_last, in_data} = word;
        out_ready = ready;
        @(posedge clk);
        expected_valid = fill > 0;
        consumed = expected_valid && ready;
        expected_ready = fill < DEPTH || consumed;
        if (in_ready !== expected_ready)
            $fatal(1, "ready mismatch depth=%0d scenario=%s expected=%b actual=%b", DEPTH, scenario, expected_ready, in_ready);
        if (out_valid !== expected_valid)
            $fatal(1, "valid mismatch depth=%0d scenario=%s expected=%b actual=%b", DEPTH, scenario, expected_valid, out_valid);
        if (expected_valid && {out_last, out_data} !== reference_words[0])
            $fatal(1, "payload mismatch depth=%0d scenario=%s expected=%h actual=%h", DEPTH, scenario, reference_words[0], {out_last, out_data});
        accepted = valid && expected_ready;
        if (fill == DEPTH && accepted && consumed) full_turns++;
        if (expected_valid && !ready) stalled++;
        if (consumed) begin
            for (integer index = 0; index + 1 < DEPTH; index++)
                reference_words[index] = reference_words[index+1];
            fill--;
        end
        if (accepted) begin
            reference_words[fill] = word;
            fill++;
        end
        cycles++;
        #1;
    endtask

    function automatic [31:0] next_random(input logic [31:0] current);
        logic [31:0] word;
        word = current ^ (current << 13);
        word = word ^ (word >> 17);
        return word ^ (word << 5);
    endfunction

    initial begin
        @(negedge clk);
        rst_n = 1;
        for (integer index = 0; index < DEPTH; index++)
            check_cycle(1, {1'b1, DATA_WIDTH'(17+index)}, 0, "initial fill");
        check_cycle(0, '0, 0, "full stall");
        if (CHECK_FULL != 0) begin
            check_cycle(1, {1'b0, DATA_WIDTH'(72)}, 0, "pending at full");
            check_cycle(1, {1'b0, DATA_WIDTH'(72)}, 1, "full turnover");
            check_cycle(1, {1'b1, DATA_WIDTH'(93)}, 0, "still full after turnover");
            check_cycle(1, {1'b1, DATA_WIDTH'(93)}, 1, "second full turnover");
        end
        repeat (DEPTH) check_cycle(0, '0, 1, "drain");
        check_cycle(0, '0, 1, "empty");
        for (integer index = 0; index < 2*DEPTH+2; index++)
            check_cycle(1, {1'(index), DATA_WIDTH'(133+index)}, 1, "stream after wrap");

        if ($value$plusargs("SEED=%d", seed)) begin
            if (seed == 0) $fatal(1, "seed must be nonzero");
            random_state = 32'(seed);
            for (integer index = 0; index < 192; index++) begin
                random_state = next_random(random_state);
                if (!pending) begin
                    pending = |random_state[1:0];
                    pending_word = {random_state[7], DATA_WIDTH'(random_state >> 8)};
                end
                check_cycle(pending, pending_word, |random_state[3:2], "seeded backpressure");
                if (accepted) pending = 0;
            end
            if (pending) check_cycle(1, pending_word, 1, "last pending transfer");
        end
        repeat (DEPTH) check_cycle(0, '0, 1, "final drain");
        check_cycle(0, '0, 1, "final empty");
        if ((CHECK_FULL != 0 && full_turns < 2) || stalled < 1)
            $fatal(1, "missing directed coverage depth=%0d full_turns=%0d stalled=%0d", DEPTH, full_turns, stalled);
        $display("QUEUE depth=%0d width=%0d seed=%0d cycles=%0d full_turns=%0d stalled=%0d",
                 DEPTH, DATA_WIDTH, seed, cycles, full_turns, stalled);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
