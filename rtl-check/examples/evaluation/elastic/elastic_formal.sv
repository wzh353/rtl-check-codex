module elastic_formal (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       in_valid,
    input  wire [7:0] in_data,
    input  wire       in_last,
    input  wire       out_ready,
    output wire       in_ready,
    output wire       out_valid,
    output wire [7:0] out_data,
    output wire       out_last
);
    elastic_stage dut (.*);

    reg seen_edge = 1'b0;
    reg previous_rst_n;
    reg previous_stall;
    reg previous_accept;
    reg previous_input_blocked;
    reg [8:0] previous_output;
    reg [8:0] previous_input;

    always @(posedge clk) begin
        seen_edge       <= 1'b1;
        previous_rst_n  <= rst_n;
        previous_stall  <= out_valid && !out_ready;
        previous_accept <= in_valid && in_ready;
        previous_input_blocked <= in_valid && !in_ready;
        previous_output <= {out_last, out_data};
        previous_input  <= {in_last, in_data};
    end

    always @* begin
        if (!seen_edge)
            assume (!rst_n);
        if (seen_edge && previous_rst_n && rst_n && previous_input_blocked)
            assume (in_valid && {in_last, in_data} == previous_input);
        if (seen_edge && !previous_rst_n)
            reset_flushes: assert (!out_valid);
        if (seen_edge && previous_rst_n && previous_stall)
            stalled_word: assert (out_valid && {out_last, out_data} == previous_output);
        if (seen_edge && previous_rst_n && previous_accept)
            accepted_word: assert (out_valid && {out_last, out_data} == previous_input);
    end
endmodule
