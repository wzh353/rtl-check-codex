`timescale 1ns/1ps

module credit_staged_tb;
    logic clk = 0;
    logic rst = 0;
    logic take = 0;
    logic give = 0;
    wire take_ok, give_ok;
    wire [1:0] free_slots, used_slots;

    credit_pool dut (.*);
    always #5 clk = ~clk;

    integer expected_used = 0;
    integer level, request;

    task automatic step(input bit reset_now, input bit want_take, input bit want_give);
        logic [1:0] expected_handshake, expected_free;
        logic [3:0] expected_balance;

        expected_handshake = {want_take && expected_used < 3, want_give && expected_used > 0};
        if (reset_now)
            expected_used = 0;
        else
            expected_used = expected_used + expected_handshake[1] - expected_handshake[0];
        expected_free = 2'd3 - expected_used[1:0];
        expected_balance = {expected_free, expected_used[1:0]};

        @(negedge clk);
        rst = reset_now;
        take = want_take;
        give = want_give;
        #1;
        if ({take_ok, give_ok} !== expected_handshake) begin
            $fatal(1, "Credit decisions expected take=%b give=%b, actual take=%b give=%b",
                   expected_handshake[1], expected_handshake[0], take_ok, give_ok);
        end
        @(posedge clk);
        #1;
        if ({free_slots, used_slots} !== expected_balance)
            $fatal(1, "Credit balance expected free=%0d used=%0d, actual free=%0d used=%0d",
                   expected_balance[3:2], expected_balance[1:0], free_slots, used_slots);
    endtask

    initial begin
        step(1, 0, 0);
        step(0, 1, 0);
        step(1, 1, 1);
        for (level = 0; level < 4; level = level + 1) begin
            for (request = 0; request < 4; request = request + 1) begin
                step(1, 0, 0);
                repeat (level) step(0, 1, 0);
                step(0, request[1], request[0]);
            end
        end
        $display("CREDIT_STAGED_PASS");
        $finish;
    end
endmodule
