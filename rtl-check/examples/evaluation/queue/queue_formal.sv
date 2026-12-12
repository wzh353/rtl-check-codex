// Compare the actual circular queue against a packed shift register. The
// reference makes both handshake decisions without consulting DUT outputs.
module queue_formal #(
    parameter integer DEPTH = 5, DATA_WIDTH = 8
) (
    input wire clk, rst_n, in_valid, out_ready, in_last,
    input wire [DATA_WIDTH-1:0] in_data,
    output wire in_ready, out_valid, out_last,
    output wire [DATA_WIDTH-1:0] out_data,
    output wire ready_ok, valid_ok, word_ok, held_ok,
    output wire empty_offer, full_turnover, reset_recovery
);
    stream_queue #(.DEPTH(DEPTH), .DATA_WIDTH(DATA_WIDTH)) dut (.*);
    localparam integer WORD = DATA_WIDTH + 1;
    reg [DEPTH-1:0] occupied;
    reg [DEPTH*WORD-1:0] storage;
    wire [WORD-1:0] incoming = {in_last, in_data};
    wire [WORD-1:0] outgoing = {out_last, out_data};
    wire pop = occupied[0] && out_ready;
    wire space = !occupied[DEPTH-1] || pop;
    wire push = in_valid && space;
    wire [DEPTH-1:0] remaining, next_mask;
    wire [DEPTH*WORD-1:0] shifted;
    if (DEPTH == 1) begin : single
        assign remaining = occupied && !pop;
        assign next_mask = remaining || push;
        assign shifted = storage;
    end else begin : multi
        assign remaining = pop ? occupied >> 1 : occupied;
        assign next_mask = push ? (remaining << 1) | 1'b1 : remaining;
        assign shifted = pop ? storage >> WORD : storage;
    end
    wire [DEPTH-1:0] insert_here = next_mask ^ remaining;

    for (genvar i = 0; i < DEPTH; i++) begin : lane
        always @(posedge clk)
            storage[i*WORD +: WORD] <= insert_here[i] ? incoming : shifted[i*WORD +: WORD];
    end
    reg blocked;
    reg [WORD-1:0] previous;
    always @(posedge clk) begin
        occupied <= rst_n ? next_mask : '0;
        blocked <= rst_n && out_valid && !out_ready;
        previous <= outgoing;
    end

    // Observe immediately before each edge after the first synchronous reset.
    assign ready_ok = in_ready == space;
    assign valid_ok = out_valid == occupied[0];
    assign word_ok = !occupied[0] || outgoing == storage[WORD-1:0];
    assign held_ok = !blocked || (out_valid && outgoing == previous);

    // Three independent reachability checks. The first replacement has
    // identical payload and opposite last. Continue until it reaches the head.
    reg [$clog2(DEPTH+1)-1:0] turns;
    reg offered, stalled_full, flushed, refilled;
    reg [WORD-1:0] pending;
    wire replace = occupied[DEPTH-1] && push && pop;
    always @(posedge clk) begin
        offered <= rst_n && !occupied[0] && in_valid && out_ready && in_ready && !out_valid;
        stalled_full <= rst_n && (&occupied) && !out_ready && in_valid && !in_ready;
        pending <= incoming;
        if (!rst_n || !replace || turns == DEPTH)
            turns <= '0;
        else if (turns == 0)
            turns <= (stalled_full && pending == incoming && in_data == out_data && in_last != out_last) ? 1 : 0;
        else
            turns <= turns + 1'b1;
        flushed <= !rst_n && stalled_full;
        refilled <= rst_n && flushed && push && !out_valid && in_data != previous[DATA_WIDTH-1:0]
                    && in_last != previous[DATA_WIDTH];
    end
    assign empty_offer = rst_n && offered && out_valid && out_ready && word_ok;
    assign full_turnover = rst_n && turns == DEPTH && out_valid && out_ready && word_ok;
    assign reset_recovery = rst_n && refilled && out_valid && out_ready && word_ok;
endmodule

`ifdef __ICARUS__
`timescale 1ns/1ps
// One SAT step corresponds to the settled values just before a rising edge.
module queue_replay #(
    parameter integer DEPTH = 5, DATA_WIDTH = 8, STEPS = 13
);
    reg clk = 0, rst_n, in_valid, in_last, out_ready;
    reg [DATA_WIDTH-1:0] in_data;
    wire in_ready, out_valid, out_last;
    wire [DATA_WIDTH-1:0] out_data;
    wire ready_ok, valid_ok, word_ok, held_ok, empty_offer, full_turnover, reset_recovery;
    queue_formal #(.DEPTH(DEPTH), .DATA_WIDTH(DATA_WIDTH)) monitor (.*);
    reg sat_ready, sat_valid, sat_last;
    reg [DATA_WIDTH-1:0] sat_data;
    reg [2*DATA_WIDTH+6:0] trace [0:STEPS-1];
    reg [8*16-1:0] target;
    initial begin
        if (!$value$plusargs("target=%s", target)) $fatal(1, "Missing target");
        $readmemb({target, ".mem"}, trace);
        $dumpfile({target, "-replay.vcd"});
        $dumpvars(0, queue_replay);
        for (integer t = 0; t < STEPS; t++) begin
            {rst_n, in_valid, in_data, in_last, out_ready, sat_ready,
             sat_valid, sat_data, sat_last} = trace[t];
            #5;
            if (t == 0 && rst_n !== 0) $fatal(1, "Missing initial reset");
            if (t > 0) begin
                if ({ready_ok, valid_ok, word_ok, held_ok} !== 4'b1111)
                    $fatal(1, "Reference mismatch at step %0d", t+1);
                if ({in_ready,out_valid} !== {sat_ready,sat_valid} ||
                    (sat_valid && {out_data,out_last} !== {sat_data,sat_last}))
                    $fatal(1, "SAT mismatch at step %0d", t+1);
            end
            if (t == STEPS-1) begin
                case (target)
                    "empty_offer":    if (empty_offer !== 1) $fatal(1, "Empty offer missed");
                    "full_turnover":  if (full_turnover !== 1) $fatal(1, "Full turnover missed");
                    "reset_recovery": if (reset_recovery !== 1) $fatal(1, "Reset recovery missed");
                    default: $fatal(1, "Unknown target");
                endcase
            end
            clk = 1;
            #5 clk = 0;
        end
        $display("PASS replay %0s DEPTH=%0d STEPS=%0d", target, DEPTH, STEPS);
        $finish;
    end
endmodule
`endif
