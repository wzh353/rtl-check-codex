`timescale 1ns/1ps
module ahb_switch_tb;
    localparam [1:0] IDLE=2'b00, NONSEQ=2'b10, SEQ=2'b11;
    localparam [1:0] OKAY=2'b10, WAITING=2'b00, ERROR_FIRST=2'b01, ERROR_LAST=2'b11;
    localparam [31:0] LEFT_WORD=32'hc0123456, RIGHT_WORD=32'h91fedcba;
    reg HCLK=0, HRESETn=0, HWRITE=0;
    reg [5:0] HADDR=0;
    reg [1:0] HTRANS=IDLE;
    reg [31:0] HWDATA=0;
    wire [1:0] HSEL, S_HREADYOUT, write_commit;
    wire [1:0] S_HRESP=2'b00;
    wire [31:0] HRDATA, S0_HRDATA, S1_HRDATA;
    wire HREADY, HRESP;
    wire address_offer=HTRANS[1];
    wire address_idle=HTRANS == IDLE;
    ahb_lite_switch dut(.*);
    ahb_switch_slave #(.RESET_WORD(32'h10000000)) left(
        .HCLK(HCLK), .HRESETn(HRESETn), .HSEL(HSEL[0]), .HREADY(HREADY), .HADDR(HADDR[3:2]),
        .HWRITE(HWRITE), .HWDATA(HWDATA), .HREADYOUT(S_HREADYOUT[0]), .HRDATA(S0_HRDATA), .write_commit(write_commit[0]));
    ahb_switch_slave #(.RESET_WORD(32'h20000000), .WAIT_CYCLES(2)) right(
        .HCLK(HCLK), .HRESETn(HRESETn), .HSEL(HSEL[1]), .HREADY(HREADY), .HADDR(HADDR[3:2]),
        .HWRITE(HWRITE), .HWDATA(HWDATA), .HREADYOUT(S_HREADYOUT[1]), .HRDATA(S1_HRDATA), .write_commit(write_commit[1]));
    always #5 HCLK = ~HCLK;

    string scene;
    reg [1:0] exp_sel, exp_response, exp_commit;
    reg [31:0] exp_data;
    event drove, checked;

    task automatic step(input string label, input [5:0] address, input [1:0] trans, input bit wr,
                        input [31:0] write_data, input [1:0] select, input [1:0] response,
                        input [1:0] commit=0, input [31:0] read_data=32'hxxxxxxxx);
        @(negedge HCLK);
        {HRESETn,HADDR,HTRANS,HWRITE,HWDATA} = {1'b1,address,trans,wr,write_data};
        -> drove;
        @(posedge HCLK);
        scene = label;
        {exp_sel,exp_response,exp_commit,exp_data} = {select,response,commit,read_data};
        -> checked;
        if ({HSEL,HREADY,HRESP,write_commit} !== {exp_sel,exp_response,exp_commit})
            $fatal(1,"%s expected select=%b ready/resp=%b commit=%b actual select=%b ready/resp=%b commit=%b",
                   scene,exp_sel,exp_response,exp_commit,HSEL,{HREADY,HRESP},write_commit);
        if (exp_data !== 32'hxxxxxxxx && HRDATA !== exp_data)
            $fatal(1,"%s expected read=%08h actual=%08h",scene,exp_data,HRDATA);
    endtask

    initial begin
        if ($test$plusargs("TURNOVER")) begin
            step("accept slow right write", 'h10, NONSEQ, 1, 0,          2'b10, OKAY);
            step("right write wait 1",     'h04, NONSEQ, 1, RIGHT_WORD, 2'b01, WAITING);
            step("right write wait 2",     'h04, NONSEQ, 1, RIGHT_WORD, 2'b01, WAITING);
            step("commit right accept left",'h04,NONSEQ, 1, RIGHT_WORD, 2'b01, OKAY, 2'b10);
            step("commit left accept right read",'h10,NONSEQ,0,LEFT_WORD,2'b10,OKAY,2'b01);
            step("right read wait 1",      'h04, NONSEQ, 0, 0,          2'b01, WAITING);
            step("right read wait 2",      'h04, NONSEQ, 0, 0,          2'b01, WAITING);
            step("return right accept left read",'h04,NONSEQ,0,0,2'b01,OKAY,0,RIGHT_WORD);
            step("return left",            'h00, IDLE,   0, 0,          0,     OKAY, 0, LEFT_WORD);
        end else if ($test$plusargs("CANCEL_ERROR")) begin
            step("accept unmapped read",       'h20, NONSEQ, 0, 0,          0,     OKAY);
            step("first error offers right",   'h10, NONSEQ, 1, 0,          2'b10, ERROR_FIRST, 0, 0);
            step("final error cancels right",   'h10, IDLE,   0, RIGHT_WORD, 0,     ERROR_LAST, 0, 0);
            step("accept right read after error",'h10,NONSEQ,0,0,2'b10, OKAY);
            step("right read stalls left 1",    'h00, NONSEQ, 0, 0,          2'b01, WAITING);
            step("right read stalls left 2",    'h00, NONSEQ, 0, 0,          2'b01, WAITING);
            step("read untouched right accept left",'h00,NONSEQ,0,0,2'b01,OKAY,0,32'h20000000);
            step("return left after error",    'h00, IDLE,   0, 0,          0,     OKAY, 0, 32'h10000000);
        end else begin
            step("accept left read", 'h08, SEQ,  0, 0, 2'b01, OKAY);
            step("return left read", 'h08, IDLE, 0, 0, 0,     OKAY, 0, 32'h10000002);
        end
        step("idle", 'h3c, IDLE, 0, 0, 0, OKAY, 0, 0);
        $display("AHB_SWITCH_PASS");
        $finish;
    end
endmodule

module ahb_switch_slave #(
    parameter [31:0] RESET_WORD=0,
    parameter [1:0] WAIT_CYCLES=0
) (
    input wire HCLK, HRESETn, HSEL, HREADY, HWRITE,
    input wire [1:0] HADDR,
    input wire [31:0] HWDATA,
    output wire HREADYOUT, write_commit,
    output wire [31:0] HRDATA
);
    reg [31:0] registers [0:3];
    reg pending, writing;
    reg [1:0] index, wait_cycles;
    assign HREADYOUT = !pending || wait_cycles == 0;
    assign write_commit = HRESETn && pending && writing && HREADY;
    assign HRDATA = registers[index];

    always @(posedge HCLK) begin
        if (!HRESETn) begin
            pending <= 0;
            writing <= 0;
            index <= 0;
            wait_cycles <= 0;
            for (integer i=0; i<4; i=i+1) registers[i] <= RESET_WORD+i;
        end else if (HREADY) begin
            if (write_commit) registers[index] <= HWDATA;
            pending <= HSEL;
            writing <= HWRITE;
            index <= HADDR;
            wait_cycles <= WAIT_CYCLES;
        end else if (pending && wait_cycles != 0) begin
            wait_cycles <= wait_cycles-1'b1;
        end
    end
endmodule
