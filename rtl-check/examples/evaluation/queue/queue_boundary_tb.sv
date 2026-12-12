`timescale 1ns/1ps
module queue_boundary_tb #(
    parameter integer DEPTH = 5,
    parameter integer DATA_WIDTH = 8
) ();
    logic clk = 0, rst_n = 0;
    logic in_valid = 0, in_last = 0, out_ready = 0;
    logic [DATA_WIDTH-1:0] in_data = '0;
    wire in_ready, out_valid, out_last;
    wire [DATA_WIDTH-1:0] out_data;
    stream_queue #(.DEPTH(DEPTH), .DATA_WIDTH(DATA_WIDTH)) dut (.*);
    always #5 clk = ~clk;

    event driven, checked;
    string scene;
    logic space, pending;
    logic [DATA_WIDTH:0] expected;
    // Shift the reference words on a pop. No DUT state or ring indices are used.
    logic [DATA_WIDTH:0] words [0:DEPTH-1];
    integer fill = 0, edges = 0, accepted = 0, delivered = 0, flushed = 0, full_turns = 0;

    task automatic step(input bit reset_n, input bit valid, input logic [DATA_WIDTH:0] word,
                        input bit ready, input string label_text);
        @(negedge clk);
        scene = label_text;
        rst_n = reset_n;
        in_valid = valid;
        {in_last, in_data} = word;
        out_ready = ready;
        pending = fill > 0;
        space = fill < DEPTH || (pending && ready);
        expected = words[0];
        ->driven;

        @(posedge clk);
        ->checked;
        // A synchronous reset discards the stalled head only after this edge.
        if (out_valid !== pending || (rst_n && in_ready !== space))
            $fatal(1, "depth=%0d %s expected valid/ready=%b/%b actual=%b/%b",
                   DEPTH, scene, pending, space, out_valid, in_ready);
        if (pending && {out_last, out_data} !== expected)
            $fatal(1, "depth=%0d %s expected last/data=%h actual=%h",
                   DEPTH, scene, expected, {out_last, out_data});
        #1;
        edges++;
        if (!reset_n) begin
            flushed += fill;
            fill = 0;
        end else begin
            if (fill == DEPTH && valid && ready) full_turns++;
            if (pending && ready) begin
                for (integer i = 1; i < fill; i++) words[i-1] = words[i];
                fill--;
                delivered++;
            end
            if (valid && space) begin
                words[fill] = word;
                fill++;
                accepted++;
            end
        end
    endtask

    initial begin
        if (DEPTH < 1 || DATA_WIDTH != 8) $fatal(1, "Bad boundary fixture settings");
        step(0, 0, '0, 0, "initial reset");
        for (integer i = 0; i < DEPTH; i++)
            step(1, 1, i < 2 ? {i[0], 8'h2a} : {i[0], 8'(16+i)}, i == 0, "fill without bypass");
        repeat (2) step(1, 1, 9'h1a5, 0, "full stall");

        // Hold the same offer through release. Exactly one lap later, replace
        // (165,1) with (165,0) and verify the latter again during the drain.
        for (integer i = 0; i < 2*DEPTH; i++) begin
            if (i == 0) step(1, 1, 9'h1a5, 1, "release full stall");
            else if (i == DEPTH) step(1, 1, 9'h0a5, 1, "same data opposite last");
            else if (i == 1) step(1, 1, 9'h0a5, 1, "adjacent opposite last");
            else step(1, 1, {i[0], 8'(64+i)}, 1, "full turnover");
        end
        repeat (DEPTH) step(1, 0, '0, 1, "drain after wrap");
        step(1, 0, '0, 1, "drained");

        for (integer i = 0; i < DEPTH; i++)
            step(1, 1, {i[0], 8'(224+i)}, 0, "refill");
        step(1, 1, 9'h1c3, 0, "pending at full");
        step(0, 1, 9'h1c3, 0, "reset stalled FIFO");
        step(1, 1, 9'h17e, 1, "fresh input without bypass");
        step(1, 0, '0, 1, "fresh output");
        step(1, 0, '0, 1, "empty after restart");

        if (fill != 0 || edges != 5*DEPTH+9 || accepted != 4*DEPTH+1 ||
            delivered != 3*DEPTH+1 || flushed != DEPTH || full_turns != 2*DEPTH)
            $fatal(1, "Incomplete boundary coverage depth=%0d", DEPTH);
        $display("BOUNDARY_PASS depth=%0d edges=%0d accepted=%0d delivered=%0d flushed=%0d full_turns=%0d",
                 DEPTH, edges, accepted, delivered, flushed, full_turns);
        $finish;
    end
endmodule
