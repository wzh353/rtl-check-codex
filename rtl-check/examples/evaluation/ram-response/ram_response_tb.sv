`timescale 1ns/1ps
module ram_response_tb;
    logic clk=0;
    initial begin #1; forever #5 clk=~clk; end
    logic rst_n=0,wr_en=0,req_valid=0,rsp_ready=0;
    logic [8:0] wr_addr=0,req_addr=0;
    logic [15:0] wr_data=0;
    logic [3:0] req_tag=0;
    wire req_ready,rsp_valid;
    wire [15:0] rsp_data;
    wire [3:0] rsp_tag;
    ram_response dut(.*);

    event driven,checked;
    reg [8*88-1:0] scene;
    logic [1:0] expected_flow;
    logic [15:0] expected_data;
    logic [3:0] expected_tag;
    integer requests=0,responses=0,steps=0;
    localparam [8:0] LOW=9'd0,HIGH=9'd511;

    task automatic step(
        input [8*88-1:0] label,
        input logic reset_n,write_en,
        input logic [8:0] write_addr,
        input logic [15:0] write_data,
        input logic read_valid,
        input logic [8:0] read_addr,
        input logic [3:0] read_tag,
        input logic response_ready,
        input logic [1:0] flow,
        input logic [15:0] data=0,
        input logic [3:0] tag=0
    );
        @(negedge clk);
        scene=label;
        rst_n=reset_n;
        wr_en=write_en;
        wr_addr=write_addr;
        wr_data=write_data;
        req_valid=read_valid;
        req_addr=read_addr;
        req_tag=read_tag;
        rsp_ready=response_ready;
        expected_flow=flow;
        expected_data=data;
        expected_tag=tag;
        ->driven;
        @(posedge clk);
        if ({req_ready,rsp_valid} !== expected_flow || (expected_flow[0] && {rsp_tag,rsp_data} !== {expected_tag,expected_data}))
            $fatal(1,"%0s expected flow=%b tag=%h data=%h actual flow=%b tag=%h data=%h",
                   scene,expected_flow,expected_tag,expected_data,{req_ready,rsp_valid},rsp_tag,rsp_data);
        ->checked;
        if (req_valid && req_ready) requests++;
        if (rsp_valid && rsp_ready) responses++;
        steps++;
    endtask

    initial begin
        step("Reset the response pipeline",0,0,0,0,0,0,0,0,2'b00);
        step("Write the low address",1,1,LOW,16'h10a0,0,0,0,0,2'b10);
        step("Write the last address",1,1,HIGH,16'h5fc1,0,0,0,0,2'b10);
        step("Accept a plain read while output is blocked",1,0,0,0,1,LOW,1,0,2'b10);
        step("Accept a same-address write and read into the pending slot",1,1,HIGH,16'h5fa2,1,HIGH,2,0,2'b10);
        step("Stall a third request and overwrite the forwarded address",1,1,HIGH,16'h5fb3,1,LOW,3,0,2'b01,16'h10a0,1);
        step("A write during the stalled read retains both queued values",1,1,LOW,16'h10a1,1,LOW,3,0,2'b01,16'h10a0,1);
        step("Consume the first response and admit the stalled request",1,0,0,16'hd86d,1,LOW,3,1,2'b11,16'h10a0,1);
        step("Retire the forwarded value captured on its request edge",1,0,0,16'hd96d,1,HIGH,4,1,2'b11,16'h5fa2,2);
        step("Retire the read that waited for credit",1,0,0,0,0,0,0,1,2'b11,16'h10a1,3);
        step("Retire the later high read and begin another pair",1,0,0,0,1,HIGH,5,1,2'b11,16'h5fb3,4);
        step("Refill the pending slot before reset",1,0,0,0,1,LOW,6,0,2'b10);
        step("Both slots hold an unread response",1,0,0,0,0,0,0,0,2'b01,16'h5fb3,5);
        step("Reset discards both slots and inhibits the concurrent write",0,1,LOW,16'heeee,1,LOW,7,1,2'b00);
        step("Reread retained low memory after reset",1,0,0,0,1,LOW,8,1,2'b10);
        step("Reread retained high memory after reset",1,0,0,0,1,HIGH,9,1,2'b10);
        step("Retire the retained low word",1,0,0,0,0,0,0,1,2'b11,16'h10a1,8);
        step("Retire the retained high word",1,0,0,0,0,0,0,1,2'b11,16'h5fb3,9);
        step("No stale response remains after the flush",1,0,0,0,0,0,0,1,2'b10);
        if (steps!=19 || requests!=8 || responses!=6) $fatal(1,"Wrong request/response totals");
        @(negedge clk);
        $display("RAM_RESPONSE_PASS steps=19 requests=8 responses=6 flushed=2");
        $finish;
    end
endmodule
