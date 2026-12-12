`timescale 1ns/1ps
module axi_write_dma_tb;
    reg clk=0, rst_n=1;
    reg req_valid=0, s_valid=0, awready=0, wready=0, bvalid=0, status_ready=0;
    reg [31:0] req_addr=0, s_data=0;
    reg [15:0] req_bytes=0;
    reg [3:0] s_keep=0;
    reg [1:0] bresp=0;
    wire req_ready, s_ready, awvalid, wvalid, wlast, bready, status_valid;
    wire [31:0] awaddr, wdata;
    wire [7:0] awlen;
    wire [2:0] awsize;
    wire [1:0] awburst, status_code, status_resp;
    wire [3:0] wstrb;
    axi_write_dma dut(.*);

    string scene;
    reg [5:0] expected_control;
    reg [39:0] expected_aw;
    reg [36:0] expected_w;
    reg [3:0] expected_status;
    integer control_checks=0, address_checks=0, data_checks=0, status_checks=0;
    event driven, checked_control, checked_aw, checked_w, checked_status;
    wire [5:0] control = {req_ready, s_ready, awvalid, wvalid, bready, status_valid};

    task automatic tick(input string label, input [5:0] want_control,
                        input [39:0] want_aw=0, input [36:0] want_w=0, input [3:0] want_status=0);
        scene=label; expected_control=want_control; expected_aw=want_aw; expected_w=want_w; expected_status=want_status;
        -> driven;
        #5; clk=1;
        #5; clk=0;
    endtask

    always @(posedge clk) begin
        -> checked_control;
        if (control !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,control);
        control_checks=control_checks+1;
        if (expected_control[3]) begin
            -> checked_aw;
            if ({awaddr,awlen,awsize,awburst} !== {expected_aw,3'd2,2'b01})
                $fatal(1,"%s expected AWADDR=%h AWLEN=%0d actual AWADDR=%h AWLEN=%0d AWSIZE=%0d AWBURST=%0d",
                       scene,expected_aw[39:8],expected_aw[7:0],awaddr,awlen,awsize,awburst);
            address_checks=address_checks+1;
        end
        if (expected_control[2]) begin
            -> checked_w;
            if ({wdata,wstrb,wlast} !== expected_w)
                $fatal(1,"%s expected data=%h strobe=%h last=%b actual data=%h strobe=%h last=%b",
                       scene,expected_w[36:5],expected_w[4:1],expected_w[0],wdata,wstrb,wlast);
            data_checks=data_checks+1;
        end
        if (expected_control[0]) begin
            -> checked_status;
            if ({status_code,status_resp} !== expected_status)
                $fatal(1,"%s expected status=%0d resp=%0d actual status=%0d resp=%0d",
                       scene,expected_status[3:2],expected_status[1:0],status_code,status_resp);
            status_checks=status_checks+1;
        end
    end

    initial begin
        #1; rst_n=0;
        tick("Reset the write manager",6'b000000);
        rst_n=1; req_valid=1; req_addr=32'h00000ffd; req_bytes=8;
        tick("Accept unaligned cross-page write",6'b100000);
        req_valid=0; s_valid=1; s_data=32'h44332211; s_keep=4'hd;
        tick("Store first packed word",6'b010000);
        s_data=32'h88776655; s_keep=4'hb; wready=1;
        tick("Accept final W before stalled AW",6'b011100,{32'h00000ffd,8'd0},{32'h33221100,4'ha,1'b1});
        s_valid=0; wready=0;
        tick("Response still waits for AW",6'b001000,{32'h00000ffd,8'd0});
        awready=1;
        tick("Accept first page address after WLAST",6'b001000,{32'h00000ffd,8'd0});
        awready=0; bvalid=1; bresp=2;
        tick("Accept first response error",6'b000010);
        bvalid=0;
        tick("Wait for next page plan",6'b000000);
        awready=1;
        tick("Accept next-page AW while W stalls",6'b001100,{32'h00001000,8'd1},{32'h77665544,4'h7,1'b0});
        awready=0;
        tick("Hold repacked data and strobe",6'b000100,0,{32'h77665544,4'h7,1'b0});
        wready=1;
        tick("Accept repacked second-page word",6'b000100,0,{32'h77665544,4'h7,1'b0});
        tick("Accept final one-byte WLAST",6'b000100,0,{32'h00000088,4'h1,1'b1});
        wready=0;
        tick("Completion waits for final response",6'b000010);
        bvalid=1; bresp=3;
        tick("Accept second response error",6'b000010);
        bvalid=0;
        tick("Retain first write error while status stalls",6'b000001,0,0,4'b0110);
        status_ready=1;
        tick("Accept the first write error status",6'b000001,0,0,4'b0110);

        status_ready=0; req_valid=1; req_addr=32'h00000202; req_bytes=2;
        tick("Accept a short unaligned descriptor",6'b100000);
        req_valid=0; s_valid=1; s_data=32'hedcabc9a; s_keep=4'hf;
        tick("Ignore source lanes outside the descriptor",6'b010000);
        s_valid=0; awready=1; wready=1;
        tick("Accept AW and W concurrently",6'b001100,{32'h00000202,8'd0},{32'hbc9a0000,4'hc,1'b1});
        awready=0; wready=0; bvalid=1; bresp=0;
        tick("Accept successful response",6'b000010);
        bvalid=0;
        tick("Hold successful status",6'b000001);
        status_ready=1;
        tick("Accept successful status",6'b000001);

        status_ready=0; req_valid=1; req_addr=32'hffffffff; req_bytes=0;
        tick("Accept empty write without traffic",6'b100000);
        req_valid=0; status_ready=1;
        tick("Accept empty successful result",6'b000001);
        status_ready=0; req_valid=1; req_bytes=2;
        tick("Accept out-of-range descriptor",6'b100000);
        req_valid=0; status_ready=1;
        tick("Report out-of-range without traffic",6'b000001,0,0,4'b1000);
        tick("Manager returns to idle",6'b100000);
        $display("AXI_WRITE_DMA_PASS controls=%0d addresses=%0d data=%0d status=%0d",
                  control_checks,address_checks,data_checks,status_checks);
        $finish;
    end
endmodule
