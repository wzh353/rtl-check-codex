`timescale 1ns/1ps

module apb_adapter_tb #(parameter integer SCENARIO = 0) ();
    logic clk = 0, rst_n = 0;
    logic req_valid = 0, req_write = 0, resp_ready = 0;
    logic [7:0] req_addr = 0;
    logic [31:0] req_wdata = 0;
    logic pready = 1, pslverr = 0;
    logic [31:0] prdata = 0;
    wire req_ready, resp_valid, resp_error, psel, penable, pwrite;
    wire [7:0] paddr;
    wire [31:0] pwdata, resp_data;
    integer completed = 0, wait_edges = 0, held_edges = 0;

    request_to_apb dut (.*);
    always #5 clk = ~clk;

    task automatic check_bus(input bit access, input bit writing, input logic [7:0] address,
                             input logic [31:0] written, input string label_text);
        if (psel !== 1'b1 || penable !== access || req_ready !== 1'b0 || resp_valid !== 1'b0)
            $fatal(1, "phase mismatch %s psel=%b penable=%b expected_enable=%b ready=%b response=%b",
                   label_text, psel, penable, access, req_ready, resp_valid);
        if ({pwrite, paddr, pwdata} !== {writing, address, written})
            $fatal(1, "request changed %s expected_addr=%h actual_addr=%h expected_write=%b actual_write=%b expected_data=%h actual_data=%h",
                   label_text, address, paddr, writing, pwrite, written, pwdata);
    endtask

    task automatic check_response(input logic [31:0] expected_data, input bit expected_error,
                                  input string label_text);
        if (resp_valid !== 1'b1 || req_ready !== 1'b0 || psel !== 1'b0 || penable !== 1'b0)
            $fatal(1, "response handshake mismatch %s valid=%b request_ready=%b psel=%b penable=%b",
                   label_text, resp_valid, req_ready, psel, penable);
        if ({resp_error, resp_data} !== {expected_error, expected_data})
            $fatal(1, "response mismatch %s expected_error=%b actual_error=%b expected_data=%h actual_data=%h",
                   label_text, expected_error, resp_error, expected_data, resp_data);
    endtask

    task automatic transfer(input bit writing, input logic [7:0] address,
                            input logic [31:0] written, input logic [31:0] reply,
                            input integer waits, input integer holds, input bit error_reply);
        logic [31:0] expected;
        expected = writing ? 32'b0 : reply;
        @(negedge clk);
        req_valid = 1;
        req_write = writing;
        req_addr = address;
        req_wdata = written;
        resp_ready = 0;
        pready = 1;
        @(posedge clk);
        if (req_ready !== 1'b1) $fatal(1, "bridge did not accept an idle request");
        #1;
        check_bus(0, writing, address, written, "in setup");

        @(negedge clk);
        req_valid = 0;
        req_write = !writing;
        req_addr = ~address;
        req_wdata = ~written;
        pready = waits == 0;
        prdata = 32'h13579bdf;
        pslverr = !error_reply;
        @(posedge clk);
        #1;
        check_bus(1, writing, address, written, "at access entry");
        repeat (waits) begin
            @(negedge clk);
            prdata = ~prdata;
            pslverr = ~pslverr;
            @(posedge clk);
            #1;
            check_bus(1, writing, address, written, "while waiting for PREADY");
            wait_edges++;
        end

        @(negedge clk);
        pready = 1;
        prdata = reply;
        pslverr = error_reply;
        @(posedge clk);
        #1;
        check_response(expected, error_reply, "at completion");
        repeat (holds) begin
            @(negedge clk);
            prdata = ~prdata;
            pslverr = ~pslverr;
            @(posedge clk);
            #1;
            check_response(expected, error_reply, "while upstream stalls");
            held_edges++;
        end
        @(negedge clk);
        resp_ready = 1;
        @(posedge clk);
        #1;
        if (req_ready !== 1'b1 || resp_valid !== 1'b0 || psel !== 1'b0 || penable !== 1'b0)
            $fatal(1, "bridge did not retire one response and return to idle");
        completed++;
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        case (SCENARIO)
            0: begin
                transfer(1, 8'h34, 32'h12345678, '0, 0, 0, 0);
                transfer(0, 8'h18, '0, 32'hfeed0192, 0, 0, 0);
            end
            1: begin
                transfer(0, 8'h24, '0, 32'h610ff03d, 3, 0, 0);
                transfer(1, 8'h28, 32'hc00125dc, '0, 2, 0, 0);
            end
            2: begin
                transfer(0, 8'hb0, '0, 32'h45a6bc08, 0, 3, 1);
                transfer(1, 8'hc0, 32'h13250090, '0, 0, 2, 1);
            end
            default: $fatal(1, "unknown APB scenario %0d", SCENARIO);
        endcase
        $display("APB scenario=%0d completed=%0d wait_edges=%0d held_edges=%0d", SCENARIO, completed, wait_edges, held_edges);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
