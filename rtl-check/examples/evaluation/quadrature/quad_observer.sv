module quad_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(quadrature_tb.phase_driven) begin
        drive_tick = $simtime();
        $display("RTL_WAVE_DRIVE|%0d|a=%b,b=%b", drive_tick, quadrature_tb.a, quadrature_tb.b);
    end
    always @(quadrature_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|phase|position=%b,invalid=%b|position=%b,invalid=%b",
                 drive_tick, $simtime(), quadrature_tb.scene, quadrature_tb.expected, quadrature_tb.expected_invalid,
                 quadrature_tb.position, quadrature_tb.invalid);
endmodule
