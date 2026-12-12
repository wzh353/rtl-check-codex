`timescale 1ns/1ps

module i2c_bit_tb #(parameter integer SCENARIO = 0) ();
    logic clk = 0, rst_n = 0;
    logic req_valid = 0, tx_bit = 1;
    wire req_ready, bit_valid, sampled_sda, arbitration_lost;
    tri1 scl;
    tri sda;
    logic attached_pullup = 1, stretch_on = 0, peer_low = 0, peer_drives_high = 0;
    assign scl = stretch_on ? 1'b0 : 1'bz;
    assign (pull1, pull0) sda = attached_pullup ? 1'b1 : 1'bz;
    assign sda = peer_low ? 1'b0 : 1'bz;
    assign sda = peer_drives_high ? 1'b1 : 1'bz;
    i2c_bit dut (.*);
    always #5 clk = ~clk;

    integer drive_index = 0, checked = 0, stretch_samples = 0;
    logic expected_bit, expected_driver, expected_lost;
    string current_scene;

    task automatic transfer_bit(input logic sent, input bit pullup_connected,
                                input bit competitor, input bit forced_high, input integer stretch_cycles,
                                input logic wanted_bit, input logic wanted_lost, input string scene);
        @(negedge clk);
        req_valid = 1;
        tx_bit = sent;
        attached_pullup = pullup_connected;
        stretch_on = stretch_cycles > 0;
        peer_low = competitor;
        peer_drives_high = forced_high;
        expected_bit = wanted_bit;
        expected_driver = sent ? 1'bz : 1'b0;
        expected_lost = wanted_lost;
        current_scene = scene;
        drive_index++;
        @(posedge clk);
        if (req_ready !== 1'b1) $fatal(1, "one bit must be accepted from idle");
        #1;
        if (scl !== 1'b0 || bit_valid !== 1'b0) $fatal(1, "setup must keep SCL low");
        @(negedge clk);
        req_valid = 0;
        tx_bit = !sent;
        @(posedge clk);
        #1;
        if (bit_valid !== 1'b0 || req_ready !== 1'b0) $fatal(1, "bit completed before an observed SCL high");
        repeat (stretch_cycles) begin
            @(posedge clk);
            #1;
            if (scl !== 1'b0 || bit_valid !== 1'b0) $fatal(1, "sampled while the peer still held SCL low");
            stretch_samples++;
        end
        @(negedge clk);
        stretch_on = 0;
        #1;
        if (scl !== 1'b1) $fatal(1, "SCL must rise after the peer releases it");
        @(posedge clk);
        #1;
        if (scl !== 1'b0 || bit_valid !== 1'b1) $fatal(1, "observed SCL high must complete the bit once");
        if ({sampled_sda, dut.sda_driver, arbitration_lost} !== {expected_bit, expected_driver, expected_lost})
            $fatal(1, "sample mismatch expected=%b driver=%b loss=%b actual=%b driver=%b loss=%b",
                   expected_bit, expected_driver, expected_lost, sampled_sda, dut.sda_driver, arbitration_lost);
        checked++;
        @(posedge clk);
        #1;
        if (bit_valid !== 1'b0 || req_ready !== 1'b1) $fatal(1, "bit indication must last one cycle");
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        case (SCENARIO)
            0: begin
                transfer_bit(0, 1, 0, 0, 0, 0, 0, "Drive low");
                transfer_bit(1, 1, 0, 0, 0, 1, 0, "Release with pull-up");
            end
            1: transfer_bit(1, 1, 1, 0, 3, 0, 1, "Wait for SCL and sample peer low");
            2: begin
                transfer_bit(1, 1, 0, 0, 0, 1, 0, "Release with pull-up");
                transfer_bit(1, 0, 0, 0, 0, 1'bz, 1'bx, "Floating SDA");
                transfer_bit(0, 1, 0, 1, 0, 1'bx, 0, "Conflicting SDA drivers");
            end
            default: $fatal(1, "unknown I2C bit scenario %0d", SCENARIO);
        endcase
        $display("I2C bit scenario=%0d checks=%0d stretch_edges=%0d", SCENARIO, checked, stretch_samples);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
