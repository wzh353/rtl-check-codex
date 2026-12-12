`timescale 1ps/1ps
module bank_hold_phase_tb;
    reg clk = 0;
    reg rd_en = 0;
    reg [7:0] wr_addr = 0, rd_addr = 0;
    reg [15:0] wr_data = 0;
    reg [1:0] wr_mask = 0;
    wire [15:0] rd_data;
    integer phase = -5191;

    byte_bank dut(.*);
    always #20000 clk = ~clk;

    initial begin
        if ($value$plusargs("PHASE_PS=%d", phase)) begin end
        if (phase < -10000 || phase > 10000) $fatal(1, "Invalid input phase");

        @(negedge clk);
        wr_addr = 8'h1d;
        wr_data = 16'h468a;
        wr_mask = 2'b11;
        @(posedge clk);
        #4000;
        wr_mask = 0;
        wr_addr = 8'h3c;
        wr_data = 16'h9876;

        repeat (2) @(negedge clk);
        #(20000 + phase);
        wr_mask = 2'b01;
        #5000;
        wr_mask = 0;

        repeat (2) @(negedge clk);
        rd_addr = 8'h1d;
        rd_en = 1;
        @(posedge clk);
        #14550;
        if (rd_data !== 16'h468a) $fatal(1, "Untouched RAM word expected=468a actual=%h", rd_data);
        $display("HOLD_PHASE ps=%0d observed=%h", phase, rd_data);
        $display("BANK_HOLD_PHASE_PASS");
        $finish;
    end
endmodule
