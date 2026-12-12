`timescale 1ns/1ps
module axi_write_ids_tb;
    logic clk=0, rst_n=1;
    logic awvalid=0, wvalid=0, wlast=0, bready=0;
    logic [1:0] awid=0;
    logic [31:0] awaddr=0, wdata=0;
    logic [7:0] awlen=0;
    logic [3:0] wstrb=0;
    wire [2:0] awsize=3'd2;
    wire [1:0] awburst=2'b01;
    wire [1:0] awresp=awaddr[7:6];
    wire awready, wready, bvalid;
    wire [1:0] bid, bresp;
    axi_write_id_scheduler dut(.*);

    string scene;
    logic [2:0] expected_control;
    logic [3:0] expected_response;
    wire [2:0] control={awready,wready,bvalid};
    event driven, checked_control, checked_response;
    integer controls=0, addresses=0, data_beats=0, b_checks=0, responses=0;

    task automatic tick(input string label, input [2:0] want_control, input [3:0] want_response=0);
        scene=label; expected_control=want_control; expected_response=want_response;
        -> driven;
        #5; clk=1;
        #5; clk=0;
    endtask

    always @(posedge clk) begin
        -> checked_control;
        if (control !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,control);
        controls=controls+1;
        if (rst_n) begin
            if (awvalid && awready) addresses=addresses+1;
            if (wvalid && wready) data_beats=data_beats+1;
            if (bvalid && bready) responses=responses+1;
        end
        if (expected_control[0]) begin
            -> checked_response;
            if ({bid,bresp} !== expected_response)
                $fatal(1,"%s expected BID=%0d BRESP=%0d actual BID=%0d BRESP=%0d",
                       scene,expected_response[3:2],expected_response[1:0],bid,bresp);
            b_checks=b_checks+1;
        end
    end

    initial begin
        #1; rst_n=0;
        tick("Reset the response queue",3'b000);
        rst_n=1; wvalid=1; wlast=1; wdata=32'h44332211; wstrb=4'hf;
        tick("Accept the first complete W packet ahead of AW",3'b110);
        wvalid=0; awvalid=1; awid=3; awaddr=32'h1c0; awlen=0;
        tick("Pair the older W packet with ID 3",3'b110);
        awid=2; awaddr=32'h180; awlen=1;
        wvalid=1; wlast=0; wdata=32'h88776655; wstrb=4'hf;
        tick("Issue the two-beat ID 2 burst",3'b110);
        awid=1; awaddr=32'h104; awlen=0;
        wlast=1; wdata=32'hdead0077; wstrb=4'h5;
        tick("Hold the offered ID 3 while finishing ID 2",3'b111,4'b1111);
        awid=1; awaddr=32'h144; awlen=0;
        wdata=32'h76543210; wstrb=4'ha;
        tick("Queue a second ID 1 while finishing the first",3'b111,4'b1111);
        awvalid=0; wdata=32'hba98fedc; wstrb=4'hf;
        tick("Finish the second ID 1 while the first offer stalls",3'b111,4'b1111);
        wvalid=0; bready=1;
        tick("Accept ID 3 after three stalled cycles",3'b111,4'b1111);
        bready=0;
        tick("First ID 1 bypasses the older ID 2",3'b111,4'b0100);
        bready=1;
        tick("Accept the first ID 1 response",3'b111,4'b0100);
        tick("Accept the second ID 1 response in AW order",3'b111,4'b0101);
        tick("Accept the earlier ID 2 address last",3'b111,4'b1010);
        bready=0; awvalid=1; awid=0; awaddr=32'h200; awlen=0;
        tick("Leave an old ID 0 address waiting for data",3'b110);
        awvalid=0;
        tick("No response while the oldest address lacks W",3'b110);
        tick("Waiting for W must leave BVALID low",3'b110);
        awvalid=1; awid=2; awaddr=32'h284; wvalid=1; wlast=1; wdata=32'hdeadcafe; wstrb=4'hf;
        tick("Finish the old ID 0 and queue ID 2",3'b110);
        awid=1; awaddr=32'h24c; wdata=32'hbefef00d;
        tick("Finish ID 2 and leave an ID 1 without data",3'b110);
        awvalid=0; wvalid=0;
        tick("Hold an old response with two other IDs still in flight",3'b111,4'b0000);
        rst_n=0; awvalid=0; bready=0;
        tick("Reset abandons offered and queued responses",3'b000);
        rst_n=1; awvalid=1; awid=0; awaddr=32'h244; wvalid=1; wlast=1; wdata=32'h66778899; wstrb=4'hf;
        tick("Reuse ID 0 with new AW and W together",3'b110);
        awvalid=0; wvalid=0; bready=1;
        tick("Wait for the new response to be offered",3'b110);
        tick("Accept only the fresh ID 0 response",3'b111,4'b0001);
        tick("Return to idle",3'b110);
        $display("AXI_WRITE_IDS_PASS controls=%0d addresses=%0d beats=%0d b_checks=%0d responses=%0d",
                 controls,addresses,data_beats,b_checks,responses);
        $finish;
    end
endmodule
