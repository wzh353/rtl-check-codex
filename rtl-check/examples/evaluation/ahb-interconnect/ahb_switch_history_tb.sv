`timescale 1ns/1ps
module ahb_switch_history_tb;
    localparam [1:0] IDLE=2'b00, BUSY=2'b01, NONSEQ=2'b10, SEQ=2'b11;
    localparam [1:0] OKAY=2'b10, WAITING=2'b00, FIRST_ERROR=2'b01, LAST_ERROR=2'b11;
    localparam [31:0] LEFT_DATA=32'h13572468, RIGHT_DATA=32'h2468f00d;
    reg HCLK=0, HRESETn=0;
    reg [5:0] HADDR=0;
    reg [1:0] HTRANS=IDLE, S_HREADYOUT=2'b11, S_HRESP=0;
    wire [31:0] S0_HRDATA=LEFT_DATA;
    wire [31:0] S1_HRDATA=RIGHT_DATA;
    wire [31:0] HRDATA;
    wire [1:0] HSEL;
    wire HREADY, HRESP;
    int accepted=0, error_first=0, error_complete=0;
    ahb_lite_switch dut(.*);
    always #5 HCLK=~HCLK;

    task automatic sample(input string label, input [5:0] address, input [1:0] trans,
                          input [1:0] local_ready, input [1:0] local_resp, input [1:0] select,
                          input [1:0] bus_response, input [31:0] data);
        @(negedge HCLK);
        HRESETn=1;
        {HADDR,HTRANS,S_HREADYOUT,S_HRESP}={address,trans,local_ready,local_resp};
        @(posedge HCLK);
        if ({HSEL,HREADY,HRESP,HRDATA} !== {select,bus_response,data})
            $fatal(1,"%s expected select=%b ready/resp=%b data=%08h actual select=%b ready/resp=%b data=%08h",
                   label,select,bus_response,data,HSEL,{HREADY,HRESP},HRDATA);
        if (HTRANS[1] && HREADY) accepted++;
        if (HRESP && !HREADY) error_first++;
        if (HRESP && HREADY) error_complete++;
    endtask

    initial begin
        sample("accept unmapped",           'h20, NONSEQ, 2'b01, 0,     0,     OKAY,        0);
        sample("error stalls right",        'h14, NONSEQ, 2'b01, 0,     2'b10, FIRST_ERROR, 0);
        sample("error completes also accepts right",'h14,NONSEQ,2'b01,0,2'b10,LAST_ERROR,  0);
        sample("continued right transfer",  'h00, NONSEQ, 2'b01, 2'b01, 2'b01, WAITING,     RIGHT_DATA);
        sample("selected right error first",'h00, NONSEQ, 2'b01, 2'b10, 2'b01, FIRST_ERROR, RIGHT_DATA);
        sample("selected right error last", 'h00, NONSEQ, 2'b11, 2'b10, 2'b01, LAST_ERROR,  RIGHT_DATA);
        sample("left returns across BUSY",  'h04, BUSY,   2'b11, 0,     0,     OKAY,        LEFT_DATA);
        sample("unmapped BUSY stays idle",  'h34, BUSY,   2'b11, 0,     0,     OKAY,        0);
        sample("new unmapped after BUSY",   'h24, NONSEQ, 2'b11, 0,     0,     OKAY,        0);
        sample("first error holds next error",'h34,NONSEQ,2'b11,0,     0,     FIRST_ERROR, 0);
        sample("last error accepts next error",'h34,NONSEQ,2'b11,0,    0,     LAST_ERROR,  0);
        sample("second error starts with a wait",'h00,IDLE,2'b11,0,    0,     FIRST_ERROR, 0);
        sample("second error completes",   'h00, IDLE,   2'b11, 0,     0,     LAST_ERROR,  0);
        sample("accept unmapped before reset",'h20,SEQ,  2'b11, 0,     0,     OKAY,        0);
        sample("first error before reset",  'h10, NONSEQ, 2'b11, 0,     2'b10, FIRST_ERROR, 0);
        @(negedge HCLK);
        HRESETn=0;
        HTRANS=IDLE;
        @(posedge HCLK);
        #1;
        if ({HSEL,HREADY,HRESP,HRDATA} !== {2'b00,OKAY,32'b0}) $fatal(1,"reset retained a pending error");
        sample("left accepts after reset",  'h00, NONSEQ, 2'b11, 0,     2'b01, OKAY,        0);
        sample("left returns after reset",  'h00, IDLE,   2'b11, 0,     0,     OKAY,        LEFT_DATA);
        if (accepted != 7 || error_first != 5 || error_complete != 4) $fatal(1,"incomplete independent history");
        $display("AHB_SWITCH_HISTORY accepted=%0d first_errors=%0d complete_errors=%0d",accepted,error_first,error_complete);
        $display("AHB_SWITCH_HISTORY_PASS");
        $finish;
    end
endmodule
