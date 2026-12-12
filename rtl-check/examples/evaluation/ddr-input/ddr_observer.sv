`ifndef __ICARUS__
`timescale 1fs/1fs
`endif

module ddr_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");

    function automatic time observed_tick();
`ifdef __ICARUS__
        return $simtime();
`else
        return $time;
`endif
    endfunction

    always @(ddr_input_tb.drove) begin
        drive_tick = observed_tick();
        $display("RTL_WAVE_DRIVE|%0d|pad=%b", drive_tick, ddr_input_tb.pad);
    end

    task automatic record(input string scene, input string site);
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|%s|rise_q=%b,fall_q=%b|rise_q=%b,fall_q=%b",
            drive_tick, observed_tick(), scene, site, ddr_input_tb.expected_rise, ddr_input_tb.expected_fall,
            ddr_input_tb.rise_q, ddr_input_tb.fall_q);
    endtask
    always @(ddr_input_tb.check_rise)    record("Rising edge", "rise");
    always @(ddr_input_tb.check_fall)    record("Falling edge", "fall");
    always @(ddr_input_tb.check_updated) record("Updated registers", "updated");
endmodule
