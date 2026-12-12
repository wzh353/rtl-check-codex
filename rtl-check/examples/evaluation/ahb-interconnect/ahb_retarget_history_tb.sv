`timescale 1ns/1ps
module ahb_retarget_history_tb;
    reg HCLK=0, HRESETn=0;
    reg [5:0] HADDR=0;
    reg [1:0] HTRANS=0, S_HREADYOUT=2'b11, S_HRESP=0;
    wire [31:0] S0_HRDATA=32'h80000041;
    wire [31:0] S1_HRDATA=32'h01006400;
    wire [31:0] HRDATA;
    wire [1:0] HSEL;
    wire HREADY, HRESP;
    ahb_lite_switch dut(.*);
    always #5 HCLK=~HCLK;

    initial begin
        @(negedge HCLK);
        HRESETn=1;
        HADDR='h30;
        HTRANS=2'b10;
        @(posedge HCLK);
        if ({HSEL,HREADY,HRESP} !== 4'b0010) $fatal(1,"reverse setup must accept the unmapped address");
        @(negedge HCLK);
        HADDR='h18;
        @(posedge HCLK);
        if ({HSEL,HREADY,HRESP} !== 4'b1001) $fatal(1,"reverse first ERROR did not pause the right offer");
        @(negedge HCLK);
        HADDR='h0c;
        @(posedge HCLK);
        if ({HSEL,HREADY,HRESP} !== 4'b0111) $fatal(1,"reverse final ERROR did not accept the left offer");
        @(negedge HCLK);
        HTRANS=0;
        S_HREADYOUT=2'b01;
        S_HRESP=2'b10;
        @(posedge HCLK);
        if ({HREADY,HRESP,HRDATA} !== {2'b10,32'h80000041})
            $fatal(1,"reverse replacement must select left ready/resp=%b data=%08h",{HREADY,HRESP},HRDATA);
        @(negedge HCLK);
        S_HREADYOUT=2'b11;
        S_HRESP=0;
        @(posedge HCLK);
        if ({HSEL,HREADY,HRESP,HRDATA} !== {4'b0010,32'b0}) $fatal(1,"completed reverse replacement must leave the bus idle");
        $display("AHB_RETARGET_HISTORY_PASS");
        $finish;
    end
endmodule
