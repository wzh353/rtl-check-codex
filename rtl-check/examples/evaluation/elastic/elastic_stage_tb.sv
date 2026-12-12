`timescale 1ns/1ps

module elastic_stage_tb;
    localparam integer WORD_COUNT = 32;
    logic clk = 0;
    logic rst_n = 0;
    logic in_valid = 0;
    logic [7:0] in_data = 0;
    logic in_last = 0;
    logic out_ready = 0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    integer seed, cycle;
    integer sent = 0, received = 0, stalls = 0;
    logic [31:0] random_state;
    logic always_ready, advance_source = 1;

    elastic_stage dut (.*);
    always #5 clk = ~clk;

    function automatic [31:0] next_random(input logic [31:0] current);
        logic [31:0] state;
        state = current ^ (current << 13);
        state = state ^ (state >> 17);
        return state ^ (state << 5);
    endfunction

    function automatic [8:0] word_at(input integer index);
        logic [7:0] data;
        data = index * 29 + 3;
        return {index % 5 == 4, data};
    endfunction

    initial begin
        if (!$value$plusargs("SEED=%d", seed) || seed <= 0)
            $fatal(1, "expected a positive +SEED value");
        random_state = seed;
        always_ready = $test$plusargs("ALWAYS_READY");
        $display("seed=%0d always_ready=%0d", seed, always_ready);
        @(negedge clk);
        rst_n = 1;

        for (cycle = 1; cycle <= 500 && received < WORD_COUNT; cycle = cycle + 1) begin
            @(negedge clk);
            random_state = next_random(random_state);
            out_ready = always_ready || random_state[0];
            if (advance_source) begin
                in_valid = sent < WORD_COUNT && (always_ready || random_state[1]);
                {in_last, in_data} = word_at(sent);
            end

            // Observe transfers before the register update on this edge.
            @(posedge clk);
            if (in_ready !== ((sent == received) || out_ready))
                $fatal(1, "ready mismatch seed=%0d cycle=%0d queued=%0d out_ready=%b in_ready=%b",
                       seed, cycle, sent - received, out_ready, in_ready);
            if (out_valid !== (sent != received))
                $fatal(1, "valid mismatch seed=%0d cycle=%0d sent=%0d received=%0d out_valid=%b",
                       seed, cycle, sent, received, out_valid);
            if (out_valid && {out_last, out_data} !== word_at(received))
                $fatal(1, "payload mismatch seed=%0d cycle=%0d index=%0d expected=%03h actual=%03h",
                       seed, cycle, received, word_at(received), {out_last, out_data});

            if (out_valid && out_ready) received = received + 1;
            if (out_valid && !out_ready) stalls = stalls + 1;
            if (in_valid && in_ready) sent = sent + 1;
            advance_source = !in_valid || in_ready;
        end

        if (sent != WORD_COUNT || received != WORD_COUNT || (!always_ready && stalls == 0))
            $fatal(1, "incomplete stream seed=%0d sent=%0d received=%0d stalls=%0d",
                   seed, sent, received, stalls);
        $display("delivered=%0d stall_cycles=%0d", received, stalls);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
