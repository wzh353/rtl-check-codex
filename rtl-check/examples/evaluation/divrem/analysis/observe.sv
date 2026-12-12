`timescale 1ns/1ps
// Only the DUT pins are visible here. The numerical oracle runs in Python.
module observe #(parameter integer WIDTH = 8);
    reg clk = 0, rst = 1, in_valid = 0, out_ready = 0;
    reg signed_mode = 0;
    reg [WIDTH-1:0] dividend = 0, divisor = 0;
    wire in_ready, out_valid;
    wire [WIDTH-1:0] quotient, remainder;
    divrem #(.WIDTH(WIDTH)) dut(.*);
    always #5 clk = ~clk;

    integer src, dest, rc, seq, stall;
    time accepted, first_valid;
    reg mode;
    reg [WIDTH-1:0] a, b, held_q, held_r;

    initial begin
        src = $fopen("vectors.txt", "r");
        dest = $fopen("observed.tsv", "w");
        if (!src || !dest) $fatal(1, "Cannot open files");
        $fwrite(dest, "index\taccepted_ns\tfirst_valid_ns\ttransfer_ns\tsigned_mode\tdividend_bits\tdivisor_bits\tquotient_bits\tremainder_bits\n");
        seq = 0;
        repeat (2) @(posedge clk);
        @(negedge clk);
        if (out_valid !== 0 || in_ready !== 0) $fatal(1, "Unexpected handshake during reset");
        rst = 0;
        rc = $fscanf(src, "%b %b %b\n", signed_mode, dividend, divisor);
        while (rc == 3) begin
            stall = seq % 9;
            if (stall > 3) stall = 0;
            in_valid = 1;
            out_ready = (stall == 0);
            @(posedge clk);
            if (in_ready !== 1 || out_valid !== 0) $fatal(1, "Bad input handshake %0d", seq);
            accepted = $time;
            mode = signed_mode;
            a = dividend;
            b = divisor;
            @(negedge clk);
            in_valid = 0;
            signed_mode = ~mode;
            dividend = ~a;
            divisor = ~b;
            repeat (WIDTH) begin
                @(posedge clk);
                if (in_ready !== 0 || out_valid !== 0) $fatal(1, "Early response %0d", seq);
            end
            // Observe pre-NBA values on the first eligible transfer edge.
            @(posedge clk);
            first_valid = $time;
            held_q = quotient;
            held_r = remainder;
            while (stall > 0) begin
                if (out_valid !== 1 || in_ready !== 0 || quotient !== held_q || remainder !== held_r)
                    $fatal(1, "Stall violation %0d", seq);
                @(negedge clk);
                stall = stall - 1;
                out_ready = (stall == 0);
                @(posedge clk);
            end
            if (out_valid !== 1 || out_ready !== 1 || in_ready !== 0 || quotient !== held_q || remainder !== held_r)
                $fatal(1, "Bad transfer %0d", seq);
            $fwrite(dest, "%0d\t%0d\t%0d\t%0d\t%b\t%b\t%b\t%b\t%b\n",
                    seq, accepted, first_valid, $time, mode, a, b, quotient, remainder);
            @(negedge clk);
            seq = seq + 1;
            rc = $fscanf(src, "%b %b %b\n", signed_mode, dividend, divisor);
        end
        if (!$feof(src) || seq == 0) $fatal(1, "Malformed input %0d", seq);
        if (out_valid !== 0 || in_ready !== 1) $fatal(1, "Bad final retirement");
        $fclose(src);
        $fclose(dest);
        $display("DIV_OBSERVED width=%0d rows=%0d", WIDTH, seq);
        $finish;
    end
endmodule
