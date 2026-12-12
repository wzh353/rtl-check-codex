`timescale 1ns/1ps
module edges_timed_tb #(parameter integer EXTRA_FRAMES = 13, SAMPLE_NS = 16);
    reg clk = 0, valid = 0;
    reg [1:0] rising_data = 0, falling_data = 0;
    wire [1:0] tx;
    ddr_tx dut(.*);
    always #20 clk = ~clk;

    reg [3:0] previous_pair = 0, older_pair = 0, checked_pair;
    reg [1:0] expected_tx;
    reg [15:0] sequence_state;
    integer frame_index = -1, compared = 0, seed, i;

    task automatic drive_frame(input bit enabled, input [1:0] rising, falling);
        #4;
        valid = enabled;
        rising_data = rising;
        falling_data = falling;
        @(posedge clk);
        #12;
        valid = !enabled;
        rising_data = ~rising;
        falling_data = ~falling;
        @(negedge clk);
    endtask

    always @(posedge clk) begin
        frame_index = frame_index + 1;
        checked_pair = older_pair;
        older_pair = previous_pair;
        previous_pair = valid ? {falling_data, rising_data} : 0;
        #(SAMPLE_NS);
        expected_tx = checked_pair[1:0];
        if (frame_index >= 2) begin
            if (tx !== expected_tx)
                $fatal(1, "Rising half frame=%0d expected=%b actual=%b", frame_index, expected_tx, tx);
            compared = compared + 1;
        end
    end

    always @(negedge clk) begin
        #(SAMPLE_NS);
        expected_tx = checked_pair[3:2];
        if (frame_index >= 2) begin
            if (tx !== expected_tx)
                $fatal(1, "Falling half frame=%0d expected=%b actual=%b", frame_index, expected_tx, tx);
            compared = compared + 1;
        end
    end

    initial begin
        if (SAMPLE_NS < 1 || SAMPLE_NS >= 19) $fatal(1, "Use a sample inside the clock half-period");
        if (!$value$plusargs("DDR_SEED=%d", seed)) seed = 37;
        sequence_state = seed[15:0];
        drive_frame(1, 2'b01, 2'b10);
        drive_frame(1, 2'b11, 2'b00);
        drive_frame(0, 2'b10, 2'b11);
        drive_frame(1, 2'b00, 2'b01);
        for (i = 0; i < EXTRA_FRAMES; i = i + 1) begin
            sequence_state = sequence_state * 16'd25173 + 16'd13849;
            drive_frame(sequence_state[4], sequence_state[1:0], sequence_state[3:2]);
        end
        drive_frame(0, 0, 0);
        drive_frame(0, 0, 0);
        #19;
        if (compared != 2 * (EXTRA_FRAMES + 4)) $fatal(1, "Incomplete half-edge sweep");
        $display("GOWIN_SDF_EDGES seed=%0d extra=%0d compared=%0d sample=%0d", seed, EXTRA_FRAMES, compared, SAMPLE_NS);
        $display("EDGES_PASS");
        $finish;
    end
endmodule
