`timescale 1ns/1ps
module bank_mask_timing_tb;
    parameter integer SAMPLE_PS = 14550;
    reg clk = 0, rd_en = 0;
    reg [7:0] wr_addr = 8'h3c, rd_addr = 8'h3c;
    reg [15:0] wr_data = 0, expected = 0, expected_at_edge;
    reg [1:0] wr_mask = 0;
    wire [15:0] rd_data;
    string scenario, scenario_at_edge;
    integer checked = 0;

    byte_bank dut(.*);
    always #20 clk = ~clk;

    task automatic drive(input string label, input reg [1:0] mask,
                         input reg [15:0] data, input reg read_enable, input reg [15:0] wanted);
        @(posedge clk);
        #4;
        wr_mask = mask;
        wr_data = data;
        rd_en = read_enable;
        expected = wanted;
        scenario = label;
    endtask

    always @(posedge clk) begin
        if (rd_en) begin
            expected_at_edge = expected;
            scenario_at_edge = scenario;
            #(SAMPLE_PS / 1000.0);
            if (rd_data !== expected_at_edge)
                $fatal(1, "%s expected=%h actual=%h", scenario_at_edge, expected_at_edge, rd_data);
            checked = checked + 1;
            if (checked == 5) begin
                $display("BANK_MASK_TIMING_PASS samples=%0d", checked);
                $finish;
            end
        end
    end

    initial begin
        drive("Initialize both bytes", 2'b11, 16'ha15c, 0, 16'h0000);
        drive("Read the initialized bytes", 2'b00, 16'h0000, 1, 16'ha15c);
        drive("Read old bytes while writing the lower byte", 2'b01, 16'hd93e, 1, 16'ha15c);
        drive("Read after lower-byte write", 2'b00, 16'h0000, 1, 16'ha13e);
        drive("Read old bytes while writing the upper byte", 2'b10, 16'hb776, 1, 16'ha13e);
        drive("Read after upper-byte write", 2'b00, 16'h0000, 1, 16'hb73e);
    end

    initial begin
        #400;
        $fatal(1, "Timed byte mask sequence did not finish.");
    end
endmodule
