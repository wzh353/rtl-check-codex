`timescale 1ns/1ps

module rounding_tb #(
    parameter integer INPUT_WIDTH = 10,
    parameter integer OUTPUT_WIDTH = 6,
    parameter integer SHIFT = 2
) ();
    logic clk = 0, rst_n = 0;
    logic in_valid = 0, out_ready = 1;
    logic signed [INPUT_WIDTH-1:0] in_data = '0;
    wire in_ready, out_valid;
    wire signed [OUTPUT_WIDTH-1:0] out_data;
    rounding_stage #(.INPUT_WIDTH(INPUT_WIDTH), .OUTPUT_WIDTH(OUTPUT_WIDTH), .SHIFT(SHIFT)) dut (.*);
    always #5 clk = ~clk;

    localparam integer MAX_INPUT = (1 << (INPUT_WIDTH - 1)) - 1;
    localparam integer MIN_INPUT = -(1 << (INPUT_WIDTH - 1));
    localparam integer DIVISOR = 1 << SHIFT;
    localparam integer HALF_STEP = DIVISOR / 2;
    localparam integer MAX_OUTPUT = (1 << (OUTPUT_WIDTH - 1)) - 1;
    localparam integer MIN_OUTPUT = -(1 << (OUTPUT_WIDTH - 1));
    integer expected_data = 0, expected_input = 0, errors = 0, samples = 0;
    bit expected_valid = 0;
    string expected_tag;

    function automatic integer reference(input integer input_value);
        integer quotient, remainder;
        quotient = input_value / DIVISOR;
        remainder = input_value % DIVISOR;
        if (remainder < 0) remainder = -remainder;
        if (2 * remainder >= DIVISOR) quotient = quotient + (input_value < 0 ? -1 : 1);
        if (quotient > MAX_OUTPUT) return MAX_OUTPUT;
        if (quotient < MIN_OUTPUT) return MIN_OUTPUT;
        return quotient;
    endfunction

    task automatic cycle(input bit valid, input integer next_input, input bit ready, input string tag);
        bit expected_ready;
        @(negedge clk);
        in_valid = valid;
        in_data = INPUT_WIDTH'(next_input);
        out_ready = ready;
        @(posedge clk);
        // A ready/valid transfer samples the outgoing value before this edge updates the register.
        expected_ready = !expected_valid || ready;
        if (in_ready !== expected_ready || out_valid !== expected_valid) begin
            $error("handshake mismatch after %s expected_ready=%b actual_ready=%b expected_valid=%b actual_valid=%b",
                   expected_tag, expected_ready, in_ready, expected_valid, out_valid);
            errors++;
        end
        if (expected_valid) begin
            samples++;
            if ($signed(out_data) !== expected_data) begin
                $error("quantize mismatch %s input=%0d expected=%0d actual=%0d",
                       expected_tag, expected_input, expected_data, $signed(out_data));
                errors++;
            end
        end
        if (expected_ready) begin
            expected_valid = valid;
            if (valid) begin
                expected_data = reference(next_input);
                expected_input = next_input;
                expected_tag = tag;
            end
        end
        #1;
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        cycle(1, HALF_STEP, 1, "positive half");
        cycle(1, 3*DIVISOR+1, 1, "subsequent word");
        cycle(1, -DIVISOR-HALF_STEP, 1, "negative half");
        cycle(1, MAX_INPUT, 1, "positive rail");
        cycle(1, MIN_INPUT, 1, "most negative input");
        cycle(1, 7, 1, "stalled word");
        cycle(0, -9, 0, "blocked");
        cycle(0, 11, 0, "still blocked");
        cycle(1, 5, 1, "replacement");
        cycle(0, 0, 1, "empty");
        cycle(0, 0, 1, "idle");
        $display("ROUND input_width=%0d output_width=%0d shift=%0d samples=%0d", INPUT_WIDTH, OUTPUT_WIDTH, SHIFT, samples);
        if (errors == 0) $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
