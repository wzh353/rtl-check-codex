`timescale 1ns/1ps
module io_pipe_validation_tb;
    reg clk = 0, rst_n = 0;
    reg [3:0] d = 0;
    wire [3:0] tx;
    reg [3:0] expected, held;
    integer value, checks = 0;
    port_pipe dut(.*);
    always #5 clk = ~clk;

    initial begin
        @(posedge clk);
        #1;
        if (tx !== 4'd0) $fatal(1, "Reset did not clear output");
        rst_n = 1;
        for (value = 0; value < 16; value = value + 1) begin
            @(negedge clk);
            held = tx;
            d = value[3:0];
            #1;
            if (tx !== held) $fatal(1, "Output changed between capture edges");
            @(posedge clk);
            #1;
            expected = (value + value + value) % 16;
            if (tx !== expected) $fatal(1, "Exhaustive check failed for input %0d", value);
            checks = checks + 1;
        end
        @(negedge clk);
        held = tx;
        rst_n = 0;
        #1;
        if (tx !== held) $fatal(1, "Reset changed the output before the capture edge");
        @(posedge clk);
        #1;
        if (tx !== 4'd0) $fatal(1, "Midstream reset did not clear output");
        $display("IO_PIPE_VALIDATED checks=%0d", checks);
        $finish;
    end
endmodule
