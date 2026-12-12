module q7_wave_observer;
    time drive_tick;
    integer recorded = 0;

    initial $display("RTL_WAVE_SEED|none");
    always @(negedge q7_tb.clk) begin
        drive_tick = $simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|rst_n=%b,en=%b,a=%b,b=%b,c=%b,d=%b",
            drive_tick, q7_tb.rst_n, q7_tb.en, q7_tb.a, q7_tb.b, q7_tb.c, q7_tb.d);
    end

    function automatic void record_sample();
        if (q7_tb.samples > recorded) begin
            recorded = q7_tb.samples;
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|product|left=%b,right=%b|left=%b,right=%b",
                drive_tick, $simtime(), q7_tb.scenario, q7_tb.expected_left, q7_tb.expected_right,
                q7_tb.left, q7_tb.right);
        end
    endfunction

    always @(q7_tb.samples) record_sample();
    final record_sample();
endmodule
