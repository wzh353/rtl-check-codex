`timescale 1ns/1ps
module matrix_tb;
    reg clk = 0, valid = 0;
    reg [1:0] rising_data = 0, falling_data = 0;
    wire [1:0] tx;
    ddr_tx dut(.*);
    always #7 clk = ~clk;

    localparam FRAMES = 16 * 16 * 4 * 2;
    reg [3:0] payload [0:FRAMES+1];
    reg enabled [0:FRAMES+1];
    integer first, second, mask, i, n = 0, comparisons = 0;
    reg [3:0] expected;

    initial begin
        for (first = 0; first < 16; first = first + 1)
            for (second = 0; second < 16; second = second + 1)
                for (mask = 0; mask < 4; mask = mask + 1) begin
                    payload[n] = first; enabled[n] = mask[0];
                    payload[n+1] = second; enabled[n+1] = mask[1];
                    n = n + 2;
                end
        payload[n] = 0; enabled[n] = 0;
        payload[n+1] = 0; enabled[n+1] = 0;
        #3;
        for (i = 0; i < FRAMES + 2; i = i + 1) begin
            valid = enabled[i];
            {falling_data, rising_data} = payload[i];
            @(posedge clk); #2;
            if (i >= 2) begin
                expected = enabled[i-2] ? payload[i-2] : 4'h0;
                if (tx !== expected[1:0])
                    $fatal(1,"Matrix frame %0d rise expected=%b actual=%b",i-2,expected[1:0],tx);
                comparisons = comparisons + 1;
            end
            valid = ~valid;
            {falling_data, rising_data} = ~payload[i];
            @(negedge clk); #2;
            if (i >= 2) begin
                if (tx !== expected[3:2])
                    $fatal(1,"Matrix frame %0d fall expected=%b actual=%b",i-2,expected[3:2],tx);
                comparisons = comparisons + 1;
            end
        end
        if (comparisons != 2*FRAMES) $fatal(1,"Incomplete transition matrix");
        $display("DDR_MATRIX transitions=%0d frames=%0d edges=%0d",FRAMES/2,FRAMES,comparisons);
        $display("MATRIX_PASS");
        $finish;
    end
endmodule
