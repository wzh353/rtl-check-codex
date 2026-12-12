`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module phase_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(phase_tb.driven) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|rst=%b,in_valid=%b,out_ready=%b,x_in=%b,y_in=%b",
                 drive_tick,phase_tb.rst,phase_tb.in_valid,phase_tb.out_ready,phase_tb.x_in,phase_tb.y_in);
    end
    always @(phase_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                 drive_tick,$time,phase_tb.scene,phase_tb.expected_ready,phase_tb.expected_valid,
                 phase_tb.in_ready,phase_tb.out_valid);
        if (phase_tb.expected_valid) begin
            // A tolerance is not an exact prediction. Keep the measured phase in both cases.
            if (phase_tb.exact_phase)
                $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|value|defined_out=%b,phase=%b|defined_out=%b,phase=%b",
                         drive_tick,$time,phase_tb.scene,phase_tb.expected_defined,phase_tb.expected_phase,
                         phase_tb.defined_out,phase_tb.phase);
            else
                $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|value|defined_out=%b|defined_out=%b,phase=%b",
                         drive_tick,$time,phase_tb.scene,phase_tb.expected_defined,
                         phase_tb.defined_out,phase_tb.phase);
        end
    end
endmodule
