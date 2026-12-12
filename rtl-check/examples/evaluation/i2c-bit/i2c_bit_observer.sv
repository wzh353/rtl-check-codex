module i2c_bit_observer;
    time drive_tick;
    integer last_check = 0;

    initial $display("RTL_WAVE_SEED|none");

    always @(i2c_bit_tb.drive_index) begin
        if (i2c_bit_tb.drive_index > 0) begin
            drive_tick = $simtime();
            $strobe("RTL_WAVE_DRIVE|%0d|req_valid=%b,tx_bit=%b", drive_tick, i2c_bit_tb.req_valid, i2c_bit_tb.tx_bit);
        end
    end

    function automatic void report_sample();
        if (i2c_bit_tb.checked > last_check) begin
            last_check = i2c_bit_tb.checked;
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|sample|sampled_sda=%b,sda_driver=%b,arbitration_lost=%b|sampled_sda=%b,sda_driver=%b,arbitration_lost=%b",
                     drive_tick, $simtime(), i2c_bit_tb.current_scene,
                     i2c_bit_tb.expected_bit, i2c_bit_tb.expected_driver, i2c_bit_tb.expected_lost,
                     i2c_bit_tb.sampled_sda, i2c_bit_tb.dut.sda_driver, i2c_bit_tb.arbitration_lost);
        end
    endfunction

    always @(i2c_bit_tb.checked) report_sample();
    final report_sample();
endmodule
