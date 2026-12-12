module cic_stream #(
    parameter integer WIDTH=8, RATE=3, DELAY=1, STAGES=2,
    parameter integer RESULT_BITS=WIDTH+$clog2((RATE*DELAY)**STAGES)
) (
    input wire clk, rst, in_valid, out_ready,
    input wire signed [WIDTH-1:0] in_sample,
    output wire in_ready,
    output reg out_valid,
    output wire signed [RESULT_BITS-1:0] out_sample
);
    localparam PHASE_BITS = RATE > 1 ? $clog2(RATE) : 1;
    reg [PHASE_BITS-1:0] phase;
    reg signed [RESULT_BITS-1:0] integrators [0:STAGES-1];
    reg signed [RESULT_BITS-1:0] comb_history [0:STAGES-1][0:DELAY-1];
    reg signed [RESULT_BITS-1:0] stored_sample;
    wire signed [RESULT_BITS-1:0] integrated [0:STAGES];
    wire signed [RESULT_BITS-1:0] difference [0:STAGES];

    assign in_ready = !out_valid || out_ready;
    assign out_sample = stored_sample;
    assign integrated[0] = $signed(in_sample);
    assign difference[0] = integrated[STAGES];
    genvar g;
    generate
        for (g=0; g<STAGES; g=g+1) begin : stage
            assign integrated[g+1] = integrators[g]+integrated[g];
            assign difference[g+1] = difference[g]-comb_history[g][DELAY-1];
        end
    endgenerate

    integer s,d;
    always @(posedge clk) begin
        if (rst) begin
            phase <= 0;
            out_valid <= 0;
            stored_sample <= 0;
            for (s=0; s<STAGES; s=s+1) begin
                integrators[s] <= 0;
                for (d=0; d<DELAY; d=d+1) comb_history[s][d] <= 0;
            end
        end else begin
            if (out_ready) out_valid <= 0;
            if (in_valid && in_ready) begin
                for (s=0; s<STAGES; s=s+1) integrators[s] <= integrated[s+1];
                if (phase == RATE-1) begin
                    phase <= 0;
                    stored_sample <= difference[STAGES];
                    out_valid <= 1;
                    for (s=0; s<STAGES; s=s+1) begin
                        for (d=1; d<DELAY; d=d+1) comb_history[s][d] <= comb_history[s][d-1];
                        comb_history[s][0] <= difference[s];
                    end
                end else phase <= phase+1'b1;
            end
        end
    end
endmodule
