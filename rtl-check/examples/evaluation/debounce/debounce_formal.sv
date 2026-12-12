module debounce_formal(input wire clk, rst_n, enable, sample, output wire level);
    debounce3 dut(.*);
    reg started = 0;
    reg [1:0] previous;
    reg expected, was_high;
    reg [2:0] bypass_highs;

    always @(posedge clk) begin
        started <= 1;
        if (!rst_n) begin
            previous <= 0;
            expected <= 0;
            was_high <= 0;
            bypass_highs <= 0;
        end else begin
            previous <= {previous[0], sample};
            if (&{previous, sample} || !(|{previous, sample}))
                expected <= sample;
            was_high <= was_high || expected;
            bypass_highs <= {bypass_highs[1:0], !enable && sample};
        end
    end

    always @* begin
        if (!started) assume (!rst_n);
        if (started && enable) filtered_level: assert (level == expected);
        if (started && !enable) raw_bypass: assert (level == sample);
        if (started && rst_n && enable) begin
            qualified_high: cover (expected && level);
            qualified_fall: cover (was_high && !expected && !level);
            reenable_high: cover ((&bypass_highs) && expected && level);
        end
    end
endmodule
