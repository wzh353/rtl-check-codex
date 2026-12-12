`timescale 1ns/1ps

module pad_edges_tb #(parameter integer SAMPLE_NS = 12);
    bit clk = 0;
    bit rst_n = 0;
    wire [1:0] led;
    logic [1:0] expected_rise = 0, expected_fall = 0;
    integer frame = 0;
    integer rising_samples = 0, falling_samples = 0;

    ddr_launch dut (.clk(clk), .rst_n(rst_n), .led(led));
    always #15 clk = ~clk;

    always @(posedge clk) begin : check_rising
        logic [2:0] word_index;
        integer observed_frame;
        if (rst_n) begin
            frame = frame + 1;
            observed_frame = frame;
            if (frame >= 3 && frame < 19) begin
                word_index = frame - 3;
                expected_rise = {word_index[2], word_index[0]};
                #(SAMPLE_NS);
                if (led !== expected_rise)
                    $fatal(1, "DDR rising frame=%0d expected=%b actual=%b", observed_frame, expected_rise, led);
                rising_samples = rising_samples + 1;
            end
        end
    end

    always @(negedge clk) begin : check_falling
        logic [2:0] word_index;
        integer observed_frame;
        if (rst_n && frame >= 3 && frame < 19) begin
            observed_frame = frame;
            word_index = frame - 3;
            expected_fall = {word_index[0] ^ word_index[2], word_index[1]};
            #(SAMPLE_NS);
            if (led !== expected_fall)
                $fatal(1, "DDR falling frame=%0d expected=%b actual=%b", observed_frame, expected_fall, led);
            falling_samples = falling_samples + 1;
        end
    end

    initial begin
        #35 rst_n = 1;
        wait (rising_samples == 16 && falling_samples == 16);
        $display("PANGO_DDR_SAMPLES rising=%0d falling=%0d offset=%0d", rising_samples, falling_samples, SAMPLE_NS);
        $display("RTL_CHECK_PASS");
        $finish;
    end

    initial begin
        #600;
        $fatal(1, "DDR checks did not finish");
    end
endmodule
