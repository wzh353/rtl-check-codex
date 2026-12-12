module pulse_sync(input wire src_clk, dst_clk, rst_n, src_pulse, output wire dst_pulse);
    reg phase, first, stable, previous;
    always @(posedge src_clk or negedge rst_n)
        if (!rst_n) phase <= 0;
        else if (src_pulse) phase <= ~phase;
    always @(posedge dst_clk or negedge rst_n)
        if (!rst_n) begin first <= 0; stable <= 0; previous <= 0; end
        else begin first <= phase; stable <= first; previous <= stable; end
    assign dst_pulse = stable ^ previous;
endmodule
