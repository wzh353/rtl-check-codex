`timescale 1ns/1ps
module ram_provenance_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end
    logic rst_n=0,wr_en=0,req_gate=1,req_valid=0,rsp_ready=0;
    logic flip_tag=0;
    logic [1:0] wr_addr=0,req_addr=0;
    logic [7:0] wr_data=0;
    logic [2:0] req_tag=0;
    wire dut_ready,rsp_valid;
    wire [7:0] dut_data;
    wire [2:0] dut_tag;
    wire req_ready=dut_ready & req_gate;
    wire [7:0] rsp_data=dut_data;
    wire [2:0] rsp_tag=flip_tag ? dut_tag ^ 3'b001 : dut_tag;
    ram_response #(.ADDR_WIDTH(2),.DATA_WIDTH(8),.TAG_WIDTH(3)) dut(
        .clk(clk),.rst_n(rst_n===1'b1),.wr_en(wr_en),.wr_addr(wr_addr),.wr_data(wr_data),
        .req_valid(req_valid && req_gate===1'b1),.req_ready(dut_ready),.req_addr(req_addr),.req_tag(req_tag),
        .rsp_valid(rsp_valid),.rsp_ready(rsp_ready===1'b1),.rsp_data(dut_data),.rsp_tag(dut_tag));

    event driven,checked;
    reg [8*96-1:0] scene;
    logic expected_valid;
    integer requests=0,responses=0,edges=0;
    localparam [10:0] NO_WRITE=0;
    localparam [6:0] NO_READ=7'b1000000;
    function automatic [10:0] w(input logic [1:0] address,input logic [7:0] data_byte,input logic enabled=1);
        return {enabled,address,data_byte};
    endfunction
    function automatic [6:0] r(input logic [1:0] address,input logic [2:0] tag,input logic gate=1);
        return {gate,1'b1,address,tag};
    endfunction

    task automatic step(input [8*96-1:0] label,input logic reset_n,input logic [10:0] write_cmd,
                        input logic [6:0] read_cmd,input logic ready,valid,
                        input logic corrupt_tag=0);
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        {wr_en,wr_addr,wr_data}=write_cmd;
        {req_gate,req_valid,req_addr,req_tag}=read_cmd;
        rsp_ready=ready;
        flip_tag=corrupt_tag;
        expected_valid=valid;
        ->driven;
        @(posedge clk);
        if (rsp_valid !== expected_valid)
            $fatal(1,"%0s expected response valid=%b actual=%b",scene,expected_valid,rsp_valid);
        ->checked;
        if (req_valid && req_ready) requests++;
        if (rsp_valid && rsp_ready) responses++;
        edges++;
    endtask

    initial begin
        step("Observe reset before routing any responses",0,NO_WRITE,NO_READ,0,0);
        step("Write address zero",1,w(0,8'h11),NO_READ,1,0);
        step("Write address one",1,w(1,8'h22),NO_READ,1,0);
        step("Write address two",1,w(2,8'h33),NO_READ,1,0);
        step("Write X and Z in a word at a known address",1,w(3,8'b1010xz01),NO_READ,1,0);
        step("Read the word containing X and Z",1,NO_WRITE,r(3,1),1,0);
        step("Move the four-state result into the output slot",1,NO_WRITE,NO_READ,1,0);
        step("Deliver the exact four-state result",1,NO_WRITE,NO_READ,1,1);
        step("An X address may write one or three while two is read",1,w(2'bx1,8'h44),r(2,2),1,0);
        step("Read the possibly overwritten address one",1,NO_WRITE,r(1,3),1,0);
        step("Retire the unaffected word and accept a read of zero",1,NO_WRITE,r(0,4),1,1);
        step("The response for address one is observed and ready on an uncertain write",1,w(2,8'h55,1'bx),NO_READ,1,1);
        step("Retire address zero and read the address with uncertain write enable",1,NO_WRITE,r(2,5),1,1);
        step("Wait for the outstanding read",1,NO_WRITE,NO_READ,1,0);
        step("Deliver the measured word with uncertain write history",1,NO_WRITE,NO_READ,1,1);
        step("Accept the same-address write and read with tag six",1,w(0,8'h66),r(0,6),1,0);
        step("Overwrite zero after tag six already captured its data",1,w(0,8'h77),NO_READ,1,0);
        step("Retire tag six with its earlier data",1,NO_WRITE,NO_READ,1,1);
        step("Queue a read before an uncertain request edge",1,NO_WRITE,r(0,0),1,0);
        step("Accept another read while the first enters the output slot",1,NO_WRITE,r(0,5),1,0);
        step("Retire the definite response on an uncertain request edge",1,NO_WRITE,r(0,7,1'bx),1,1);
        step("Observe the unpaired response and accept a later request",1,NO_WRITE,r(0,1),1,1);
        step("Reset re-anchors responses",0,NO_WRITE,NO_READ,0,0);
        step("Read retained address zero after reset",1,NO_WRITE,r(0,7),1,0);
        step("Move the retained value to the response slot",1,NO_WRITE,NO_READ,1,0);
        step("Deliver correct data with one flipped tag bit",1,NO_WRITE,NO_READ,1,1,1);
        step("Rewrite address two and accept a coincident read",1,w(2,8'h99),r(2,3),1,0);
        step("Unknown reset may flush an otherwise known pending read",1'bx,NO_WRITE,NO_READ,0,0);
        step("Observe the next definite reset",0,NO_WRITE,NO_READ,0,0);
        step("Read the known write after reset",1,NO_WRITE,r(2,2),1,0);
        step("Wait for the word at address two",1,NO_WRITE,NO_READ,1,0);
        step("Unknown response ready leaves delivery indeterminate",1,NO_WRITE,NO_READ,1'bx,1);
        step("Observe definite delivery after the ambiguous edge",1,NO_WRITE,NO_READ,1,1);
        step("Reset before the last two requests",0,NO_WRITE,NO_READ,0,0);
        step("Accept a request at an unknown address",1,NO_WRITE,r(2'bx0,5),1,0);
        step("Move the unknown read result into the output slot",1,NO_WRITE,NO_READ,1,0);
        step("Observe the response to the unknown address",1,NO_WRITE,NO_READ,1,1);
        step("Accept a read at the end of the observation window",1,NO_WRITE,r(0,4),1,0);
        if (edges!=38 || requests!=14 || responses!=11)
            $fatal(1,"Unexpected trace totals edges=%0d requests=%0d responses=%0d",edges,requests,responses);
        @(negedge clk);
        $display("RAM_PROVENANCE_PASS edges=38 requests=14 responses=11");
        $finish;
    end
endmodule
