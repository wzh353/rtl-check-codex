`timescale 1ns/1ps

module pad_reset_holdout;
    bit clk = 0;
    bit rst_n = 1;
    wire [1:0] led;
    ddr_launch dut (.clk(clk), .rst_n(rst_n), .led(led));
    always #7 clk = ~clk;

    task expect_serial_word(input logic [2:0] expected_index);
        @(posedge clk); #1;
        if (led !== {expected_index[2], expected_index[0]})
            $fatal(1, "high half mismatch after reset");
        @(negedge clk); #1;
        if (led !== {expected_index[2] ^ expected_index[0], expected_index[1]})
            $fatal(1, "low half mismatch after reset");
    endtask

    initial begin
        #1 rst_n = 0;
        repeat (3) @(negedge clk);
        #1 rst_n = 1;
        repeat (2) @(negedge clk);
        for (int idx = 0; idx < 11; idx++) expect_serial_word(idx[2:0]);
        #2 rst_n = 0;
        #1;
        if (led !== 2'b00) $fatal(1, "output did not clear on reset");
        repeat (2) @(negedge clk);
        #2 rst_n = 1;
        repeat (2) @(negedge clk);
        for (int idx = 0; idx < 11; idx++) expect_serial_word(idx[2:0]);
        $display("PANGO_DDR_HOLDOUT_PASS");
        $finish;
    end
endmodule
