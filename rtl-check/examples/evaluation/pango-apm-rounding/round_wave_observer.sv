`ifdef __ICARUS__
`define ROUND_TICK $simtime()
`else
`timescale 1fs/1fs
`define ROUND_TICK $time
`endif

module round_wave_observer;
    time drive_tick;
    integer recorded = 0;

    initial $display("RTL_WAVE_SEED|none");
    always @(negedge round_tb.clk) begin
        drive_tick = `ROUND_TICK;
        $strobe("RTL_WAVE_DRIVE|%0d|rst_n=%b,en=%b,a=%b,b=%b,c=%b,d=%b",
            drive_tick, round_tb.rst_n, round_tb.en, round_tb.a, round_tb.b, round_tb.c, round_tb.d);
    end

    function automatic void record_sample();
        if (round_tb.samples > recorded) begin
            recorded = round_tb.samples;
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|rounded|left=%b,right=%b|left=%b,right=%b",
                drive_tick, `ROUND_TICK, round_tb.scenario, round_tb.expected_left, round_tb.expected_right,
                round_tb.left, round_tb.right);
        end
    endfunction

    always @(round_tb.samples) record_sample();
    final record_sample();
endmodule
`undef ROUND_TICK
