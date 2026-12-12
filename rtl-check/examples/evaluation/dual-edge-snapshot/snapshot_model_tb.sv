`timescale 1ns/1ps
module snapshot_model_tb;
    reg push_clk=0, pop_clk=1;
    reg [7:0] payload=0;
    wire [7:0] pushed, popped;
    reg [7:0] expected_push=0, expected_pop=0;
    reg [1:0] next_levels;
    integer walk, phase, checks=0;
    snapshot dut(push_clk, pop_clk, payload, pushed, popped);

    initial begin
        for (walk=0; walk<16; walk=walk+1) begin
            for (phase=0; phase<16; phase=phase+1) begin
                #2;
                payload=8'hA5 ^ (walk * 8'h31) ^ (phase * 8'h17);
                next_levels=(walk + phase + (phase >> 1)) & 3;
                #2;
                if (!push_clk && next_levels[1]) expected_push=payload;
                if (pop_clk && !next_levels[0]) expected_pop=payload;
                {push_clk, pop_clk}=next_levels;
                #1;
                if (pushed !== expected_push || popped !== expected_pop)
                    $fatal(1, "walk=%0d phase=%0d pushed=%h/%h popped=%h/%h",
                           walk, phase, pushed, expected_push, popped, expected_pop);
                checks=checks+2;
            end
        end
        $display("SNAPSHOT_MODEL CHECKS %0d", checks);
        $finish;
    end
endmodule
