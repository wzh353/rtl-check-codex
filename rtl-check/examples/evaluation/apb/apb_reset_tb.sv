`timescale 1ns/1ps

module apb_reset_tb;
    logic clk = 0, rst_n = 0;
    logic req_valid = 0, req_write = 0, resp_ready = 0;
    logic [7:0] req_addr = 8'h80;
    logic [31:0] req_wdata = 0;
    logic pready = 1, pslverr = 0;
    logic [31:0] prdata = 0;
    wire req_ready, resp_valid, resp_error, psel, penable, pwrite;
    wire [7:0] paddr;
    wire [31:0] pwdata, resp_data;

    request_to_apb dut (.*);
    always #5 clk = ~clk;

    initial begin
        @(negedge clk);
        rst_n = 1;
        req_valid = 1;
        @(negedge clk);
        req_valid = 0;
        pready = 0;
        @(negedge clk);
        if ({psel, penable, resp_valid} !== 3'b110)
            $fatal(1, "expected the peripheral to be in a waiting access phase");
        rst_n = 0;
        #1;
        if ({psel, penable} !== 2'b11)
            $fatal(1, "APB transfer ended before the synchronous reset edge");
        @(posedge clk);
        #1;
        if ({psel, penable, resp_valid, req_ready} !== 4'b0001)
            $fatal(1, "reset failed to discard a waiting access");
        @(negedge clk);
        rst_n = 1;
        pready = 1;
        pslverr = 1;
        @(posedge clk);
        #1;
        if ({psel, penable, resp_valid, req_ready} !== 4'b0001)
            $fatal(1, "late peripheral completion produced a stale response after reset");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
