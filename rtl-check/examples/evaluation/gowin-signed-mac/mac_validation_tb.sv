`timescale 1ns/1ps
module mac_validation_tb;
    reg clk = 0, rst_n = 0, clear = 0, en = 0;
    reg signed [11:0] a = 0, b = 0;
    wire signed [27:0] acc;
    localparam longint MODULUS = 64'd268435456;
    localparam longint SIGN_BIT = 64'd134217728;
    longint signed reference_value = 0;
    int corners [16];
    int validations = 0, positive_wraps = 0, negative_wraps = 0;
    signed_mac dut(.*);
    always #5 clk = ~clk;

    task automatic compare(input bit run, zero, enabled, input int lhs, rhs);
        longint signed before_sample, product, sum;
        @(negedge clk);
        before_sample = reference_value;
        rst_n = run;
        clear = zero;
        en = enabled;
        a = lhs[11:0];
        b = rhs[11:0];
        #1;
        if ($signed(acc) !== before_sample)
            $fatal(1, "Accumulator changed without a rising edge");
        @(posedge clk);
        #1;
        if (!run || zero) reference_value = 0;
        else if (enabled) begin
            product = lhs;
            product *= rhs;
            sum = reference_value + product;
            if (sum >= SIGN_BIT) positive_wraps++;
            if (sum < -SIGN_BIT) negative_wraps++;
            reference_value = ((sum + SIGN_BIT) % MODULUS + MODULUS) % MODULUS - SIGN_BIT;
        end
        if ($signed(acc) !== reference_value)
            $fatal(1, "independent sample=%0d expected=%0d actual=%0d", validations, reference_value, acc);
        validations++;
    endtask

    initial begin
        corners[0]=-2048; corners[1]=-2047; corners[2]=-1536; corners[3]=-1024;
        corners[4]=-511;  corners[5]=-7;    corners[6]=-2;    corners[7]=-1;
        corners[8]=0;     corners[9]=1;     corners[10]=2;    corners[11]=7;
        corners[12]=511;  corners[13]=1024; corners[14]=2046; corners[15]=2047;
        @(posedge clk);
        #1;
        if (acc !== 28'd0) $fatal(1, "Initial reset failed");
        for (int i=0; i<16; i++)
            for (int j=0; j<16; j++)
                compare(1, 0, 1, corners[i], corners[j]);
        compare(1, 1, 1, 1023, 1023);
        repeat (33) compare(1, 0, 1, -2048, -2048);
        compare(1, 0, 0, 2047, -2048);
        compare(0, 0, 1, -2048, 2047);
        repeat (34) compare(1, 0, 1, -2048, 2047);
        if (validations != 326 || positive_wraps == 0 || negative_wraps == 0)
            $fatal(1, "Missing both wrap directions");
        $display("MAC_PROFILE checks=%0d positive_wraps=%0d negative_wraps=%0d", validations, positive_wraps, negative_wraps);
        $display("MAC_VALIDATED checks=%0d", validations);
        $finish;
    end
endmodule
