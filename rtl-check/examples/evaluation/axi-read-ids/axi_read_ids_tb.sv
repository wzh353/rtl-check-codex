`timescale 1ns/1ps
module axi_read_ids_tb;
    logic clk=0, rst_n=1, arvalid=0, rready=0;
    logic [1:0] arid=0;
    logic [31:0] araddr=0;
    logic [7:0] arlen=0;
    logic [2:0] arsize=0;
    wire [1:0] arburst=2'b01;
    wire arready, rvalid, rlast;
    wire [1:0] rid,rresp;
    wire [31:0] rdata;
    axi_read_id_scheduler dut(.*);

    string scene;
    logic [1:0] expected_control;
    logic [36:0] expected_r;
    wire [1:0] control={arready,rvalid};
    event driven, checked_control, checked_response;
    integer controls=0, addresses=0, data_checks=0, transfers=0;

    task automatic ar(input [1:0] id,input [31:0] address,input [7:0] length,input [2:0] size);
        arvalid=1; arid=id; araddr=address; arlen=length; arsize=size;
    endtask

    task automatic tick(input string label,input [1:0] want_control,input [36:0] want_r=0);
        scene=label; expected_control=want_control; expected_r=want_r;
        -> driven;
        #5; clk=1;
        #5; clk=0;
    endtask

    always @(posedge clk) begin
        if (expected_control[0] && rvalid === 1'b1) begin
            -> checked_response;
            if ({rid,rdata,rresp,rlast} !== expected_r)
                $fatal(1,"%s expected RID=%0d RDATA=%h RRESP=%0d RLAST=%b actual RID=%0d RDATA=%h RRESP=%0d RLAST=%b",
                       scene,expected_r[36:35],expected_r[34:3],expected_r[2:1],expected_r[0],rid,rdata,rresp,rlast);
            data_checks=data_checks+1;
        end
        -> checked_control;
        if (control !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,control);
        controls=controls+1;
        if (rst_n) begin
            if (arvalid && arready) addresses=addresses+1;
            if (rvalid && rready) transfers=transfers+1;
        end
    end

    initial begin
        #1; rst_n=0;
        tick("Reset the interleaved read scheduler",2'b00);
        rst_n=1; ar(2,32'h101,2,2);
        tick("Accept the first ID 2 with a partial first beat",2'b10);
        ar(1,32'h12e,1,1);
        tick("Accept the narrow ID 1 burst",2'b10);
        ar(2,32'h144,1,2);
        tick("First ID 2 beat is held while a second ID 2 is accepted",2'b11,{2'd2,32'hc39e5b17,2'd0,1'b0});
        ar(3,32'h158,0,0);
        tick("First ID 2 beat stays held while ID 3 is accepted",2'b11,{2'd2,32'hc39e5b17,2'd0,1'b0});
        arvalid=0; rready=1;
        tick("Accept the first ID 2 beat with the address table full",2'b01,{2'd2,32'hc39e5b17,2'd0,1'b0});
        tick("Switch from ID 2 to ID 3 before ID 2 is complete",2'b11,{2'd3,32'hc39e5b4f,2'd1,1'b1});
        tick("Accept the first ID 1 halfword and its error response",2'b11,{2'd1,32'hc39e5b3b,2'd2,1'b0});
        rready=0;
        tick("Stall the second ID 2 beat",2'b11,{2'd2,32'hc39e5b13,2'd0,1'b0});
        rready=1;
        tick("Accept the held second ID 2 beat",2'b11,{2'd2,32'hc39e5b13,2'd0,1'b0});
        tick("Complete the narrow ID 1 burst between two ID 2 beats",2'b11,{2'd1,32'hc39e5b27,2'd3,1'b1});
        tick("Complete the first ID 2 burst",2'b11,{2'd2,32'hc39e5b1f,2'd0,1'b1});
        tick("Start the second ID 2 only after the first ends",2'b11,{2'd2,32'hc39e5b53,2'd0,1'b0});
        tick("Finish the second ID 2",2'b11,{2'd2,32'hc39e5b5f,2'd0,1'b1});
        rready=0; ar(0,32'h220,1,2);
        tick("Queue an old ID 0 read",2'b10);
        ar(1,32'h264,0,2);
        tick("Accept another pending read before reset",2'b10);
        arvalid=0;
        tick("Hold an old ID 0 response before reset",2'b11,{2'd0,32'hc39e5837,2'd2,1'b0});
        rst_n=0;
        tick("Reset cancels the held beat and both requests",2'b00);
        rst_n=1; ar(0,32'h270,0,2);
        tick("Reuse ID 0 after reset",2'b10);
        arvalid=0; rready=1;
        tick("Wait for the fresh response to be offered",2'b10);
        tick("Accept the fresh ID 0 response",2'b11,{2'd0,32'hc39e5867,2'd3,1'b1});
        tick("Return to idle",2'b10);
        $display("AXI_READ_IDS_PASS controls=%0d addresses=%0d observations=%0d transfers=%0d",controls,addresses,data_checks,transfers);
        $finish;
    end
endmodule
