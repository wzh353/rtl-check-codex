`timescale 1ns/1ps
module ahb_retarget_tb;
    localparam [1:0] IDLE=2'b00, NONSEQ=2'b10;
    localparam [1:0] OKAY=2'b10, WAITING=2'b00, ERROR_FIRST=2'b01, ERROR_LAST=2'b11;
    localparam [31:0] LEFT_WORD=32'h81023456, RIGHT_WORD=32'h9fedcba0;
    reg HCLK=0, HRESETn=0;
    reg [5:0] HADDR=0;
    reg [1:0] HTRANS=IDLE, S_HREADYOUT=2'b11;
    wire [1:0] S_HRESP=0;
    wire [31:0] S0_HRDATA=LEFT_WORD;
    wire [31:0] S1_HRDATA=RIGHT_WORD;
    wire [31:0] HRDATA;
    wire [1:0] HSEL;
    wire HREADY, HRESP;
    wire address_offer=HTRANS[1];
    wire address_idle=HTRANS == IDLE;
    wire right_offer=HSEL[1];
    ahb_lite_switch dut(.*);
    always #5 HCLK=~HCLK;

    string scene;
    reg [1:0] exp_select, exp_response;
    reg [31:0] exp_data;
    event drove, checked;

    task automatic step(input string label, input [5:0] address, input [1:0] trans,
                        input [1:0] local_ready, input [1:0] select, input [1:0] response,
                        input [31:0] data=32'hxxxxxxxx);
        @(negedge HCLK);
        {HRESETn,HADDR,HTRANS,S_HREADYOUT}={1'b1,address,trans,local_ready};
        -> drove;
        @(posedge HCLK);
        scene=label;
        {exp_select,exp_response,exp_data}={select,response,data};
        -> checked;
        if ({HSEL,HREADY,HRESP} !== {exp_select,exp_response})
            $fatal(1,"%s expected select=%b ready/resp=%b actual select=%b ready/resp=%b",
                   scene,exp_select,exp_response,HSEL,{HREADY,HRESP});
        if (exp_data !== 32'hxxxxxxxx && HRDATA !== exp_data)
            $fatal(1,"%s expected data=%08h actual data=%08h",scene,exp_data,HRDATA);
    endtask

    initial begin
        step("accept first unmapped",         'h24, NONSEQ, 2'b11, 0,     OKAY);
        step("first ERROR offers left",       'h04, NONSEQ, 2'b11, 2'b01, ERROR_FIRST, 0);
        step("last ERROR retargets to right", 'h14, NONSEQ, 2'b11, 2'b10, ERROR_LAST,  0);
        step("replacement right wait 1",      'h04, NONSEQ, 2'b01, 2'b01, WAITING);
        step("replacement right wait 2",      'h04, NONSEQ, 2'b01, 2'b01, WAITING);
        step("read right and accept left",    'h04, NONSEQ, 2'b11, 2'b01, OKAY, RIGHT_WORD);
        step("read left and accept unmapped", 'h28, NONSEQ, 2'b11, 0,     OKAY, LEFT_WORD);
        step("first ERROR offers right",      'h18, NONSEQ, 2'b11, 2'b10, ERROR_FIRST, 0);
        step("last ERROR withdraws address",  'h3c, IDLE,   2'b11, 0,     ERROR_LAST,  0);
        step("idle after error",             'h3c, IDLE,   2'b11, 0,     OKAY);
        $display("AHB_RETARGET_PASS");
        $finish;
    end
endmodule
