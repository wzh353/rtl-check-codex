`timescale 1ns/1ps
module axi_burst_tb;
    reg clk = 0, rst_n = 0;
    reg req_valid = 0, arready = 0;
    reg [31:0] req_addr = 0;
    reg [15:0] req_bytes = 0;
    wire req_ready, req_rejected, arvalid;
    wire [31:0] araddr;
    wire [7:0] arlen;
    wire [2:0] arsize;
    wire [1:0] arburst;
    wire [12:0] ar_payload_bytes;

    integer driven = 0, checked_request = 0, checked_control = 0, checked_ar = 0;
    string scene;
    reg [2:0] expected_control;
    reg [31:0] expected_addr;
    reg [7:0] expected_len;
    reg [12:0] expected_payload;

    axi_read_burst_splitter dut(.*);
    always #5 clk = ~clk;

    task automatic check_control(input [2:0] expected);
        expected_control = expected;
        if ({req_ready, req_rejected, arvalid} !== expected_control)
            $fatal(1, "%s expected ready/rejected/valid=%b actual=%b",
                   scene, expected_control, {req_ready, req_rejected, arvalid});
        checked_control = checked_control + 1;
    endtask

    task automatic offer(input string name, input [31:0] addr, input [15:0] count, input rejected);
        @(negedge clk);
        scene = name;
        req_valid = 1;
        req_addr = addr;
        req_bytes = count;
        arready = 0;
        driven = driven + 1;
        @(posedge clk);
        check_control({1'b1, rejected, 1'b0});
        checked_request = checked_request + 1;
    endtask

    task automatic address_cycle(
        input string name, input ready, input [31:0] addr,
        input [7:0] len, input [12:0] payload
    );
        @(negedge clk);
        scene = name;
        req_valid = 0;
        arready = ready;
        expected_addr = addr;
        expected_len = len;
        expected_payload = payload;
        driven = driven + 1;
        @(posedge clk);
        check_control(3'b001);
        if ({araddr, arlen, arsize, arburst, ar_payload_bytes} !==
            {expected_addr, expected_len, 3'd2, 2'b01, expected_payload})
            $fatal(1, "%s expected addr=%08h len=%0d bytes=%0d actual addr=%08h len=%0d bytes=%0d ready=%b valid=%b size=%0d burst=%0d",
                   scene, expected_addr, expected_len, expected_payload, araddr, arlen,
                   ar_payload_bytes, req_ready, arvalid, arsize, arburst);
        checked_ar = checked_ar + 1;
    endtask

    task automatic idle(input string name);
        @(negedge clk);
        scene = name;
        req_valid = 0;
        arready = 1;
        driven = driven + 1;
        @(posedge clk);
        check_control(3'b100);
    endtask

    initial begin
        @(posedge clk);
        #1 rst_n = 1;
        offer("Request crosses a 4 KiB page", 32'h00000ffd, 8, 0);
        address_cycle("Unaligned page tail stalls", 0, 32'h00000ffd, 0, 3);
        address_cycle("Unaligned page tail stays stable", 0, 32'h00000ffd, 0, 3);
        address_cycle("Unaligned page tail transfers", 1, 32'h00000ffd, 0, 3);
        address_cycle("First address on the next page", 1, 32'h00001000, 1, 5);

        offer("Request needs more than 256 beats", 32'h00001800, 1028, 0);
        address_cycle("256 beats encode ARLEN 255", 1, 32'h00001800, 255, 1024);
        address_cycle("The last four requested bytes", 1, 32'h00001c00, 0, 4);

        offer("Unaligned five byte request", 32'h00001201, 5, 0);
        address_cycle("Short request still needs two beats", 1, 32'h00001201, 1, 5);

        offer("Request ends at the last address", 32'hfffffffd, 3, 0);
        address_cycle("Final legal bytes in the address space", 1, 32'hfffffffd, 0, 3);
        offer("Request would wrap the address space", 32'hfffffffd, 4, 1);
        idle("Rejected descriptor emits no address");
        offer("Zero length request", 32'hfffffffd, 0, 0);
        idle("Zero descriptor emits no address");

        $display("AXI_BURST_PASS requests=%0d address_checks=%0d", checked_request, checked_ar);
        $finish;
    end
endmodule
