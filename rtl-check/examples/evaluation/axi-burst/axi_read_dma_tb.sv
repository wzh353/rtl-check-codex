`timescale 1ns/1ps
module axi_read_dma_tb;
    reg clk = 0, rst_n = 0;
    reg req_valid = 0, arready = 0, rvalid = 0, rlast = 0, m_ready = 0, status_ready = 0;
    reg [31:0] req_addr = 0, rdata = 0;
    reg [15:0] req_bytes = 0;
    reg [1:0] rresp = 0;
    wire req_ready, arvalid, rready, m_valid, m_last, status_valid;
    wire [31:0] araddr, m_data;
    wire [7:0] arlen;
    wire [2:0] arsize;
    wire [1:0] arburst, status_code, status_resp;
    wire [3:0] m_keep;

    string scene;
    integer driven = 0, checked_control = 0, checked_ar = 0, checked_stream = 0, checked_status = 0;
    reg [4:0] expected_controls;
    reg [31:0] expected_araddr, expected_data;
    reg [7:0] expected_arlen;
    reg [3:0] expected_keep;
    reg expected_last;
    reg [1:0] expected_status_code, expected_status_resp;

    axi_read_dma dut(.*);
    always #5 clk = ~clk;

    function automatic [31:0] select_lanes(input [31:0] data, input [3:0] keep);
        for (int lane = 0; lane < 4; lane++)
            select_lanes[8*lane +:8] = keep[lane] ? data[8*lane +:8] : 8'd0;
    endfunction

    task automatic drive(input string name);
        @(negedge clk);
        scene = name;
        req_valid = 0;
        arready = 0;
        rvalid = 0;
        rdata = 0;
        rresp = 0;
        rlast = 0;
        m_ready = 0;
        status_ready = 0;
    endtask

    task automatic check_control(input [4:0] controls);
        expected_controls = controls;
        driven = driven + 1;
        @(posedge clk);
        if ({req_ready, arvalid, rready, m_valid, status_valid} !== expected_controls)
            $fatal(1, "%s expected control=%b actual=%b", scene, expected_controls,
                   {req_ready, arvalid, rready, m_valid, status_valid});
        checked_control = checked_control + 1;
    endtask

    task automatic request(input string name, input [31:0] start, input [15:0] size);
        drive(name);
        req_valid = 1;
        req_addr = start;
        req_bytes = size;
        check_control(5'b10000);
    endtask

    task automatic address(input string name, input ready, input [31:0] addr, input [7:0] len);
        drive(name);
        arready = ready;
        check_control(5'b01000);
        expected_araddr = addr;
        expected_arlen = len;
        if ({araddr, arlen, arsize, arburst} !== {expected_araddr, expected_arlen, 3'd2, 2'b01})
            $fatal(1, "%s expected addr=%08h len=%0d actual addr=%08h len=%0d size=%0d burst=%0d",
                   scene, expected_araddr, expected_arlen, araddr, arlen, arsize, arburst);
        checked_ar = checked_ar + 1;
    endtask

    task automatic response(
        input string name, input [31:0] data, input [1:0] resp, input last, input stream_visible
    );
        drive(name);
        rvalid = 1;
        rdata = data;
        rresp = resp;
        rlast = last;
        check_control({3'b001, stream_visible, 1'b0});
    endtask

    task automatic check_stream(input [31:0] data, input [3:0] keep, input last);
        expected_data = data;
        expected_keep = keep;
        expected_last = last;
        if ({select_lanes(m_data, expected_keep), m_keep, m_last} !== {expected_data, expected_keep, expected_last})
            $fatal(1, "%s expected data=%08h keep=%h last=%b actual data=%08h keep=%h last=%b",
                   scene, expected_data, expected_keep, expected_last, m_data, m_keep, m_last);
        checked_stream = checked_stream + 1;
    endtask

    task automatic stream_word(
        input string name, input ready, input [31:0] data, input [3:0] keep, input last
    );
        drive(name);
        m_ready = ready;
        check_control(5'b00010);
        check_stream(data, keep, last);
    endtask

    task automatic completion(input string name, input ready, input [1:0] code, input [1:0] resp);
        drive(name);
        status_ready = ready;
        check_control(5'b00001);
        expected_status_code = code;
        expected_status_resp = resp;
        if ({status_code, status_resp} !== {expected_status_code, expected_status_resp})
            $fatal(1, "%s expected status=%0d resp=%0d actual status=%0d resp=%0d",
                   scene, expected_status_code, expected_status_resp, status_code, status_resp);
        checked_status = checked_status + 1;
    endtask

    initial begin
        @(posedge clk);
        #1 rst_n = 1;
        request("Cross-page read", 32'h00000ffd, 8);
        address("Stalled page tail address", 0, 32'h00000ffd, 0);
        address("Accept page tail address", 1, 32'h00000ffd, 0);
        response("Page tail RLAST carries three bytes", 32'hc3b2a1f0, 0, 1, 0);
        address("Next page address keeps partial word pending", 1, 32'h00001000, 1);
        response("First response on the next page", 32'h88776655, 0, 0, 0);
        response("Last AXI response under stream backpressure", 32'hddccbb99, 0, 1, 1);
        check_stream(32'h55c3b2a1, 4'hf, 0);
        stream_word("Hold the word across the page", 0, 32'h55c3b2a1, 4'hf, 0);
        stream_word("Accept the word across the page", 1, 32'h55c3b2a1, 4'hf, 0);
        stream_word("Last word stays valid while stalled", 0, 32'h99887766, 4'hf, 1);
        stream_word("Accept descriptor frame tail", 1, 32'h99887766, 4'hf, 1);
        completion("Completion is also backpressured", 0, 0, 0);
        completion("Accept successful completion", 1, 0, 0);

        request("Unaligned request with an AXI response error", 32'h00002001, 5);
        address("Accept address of errored burst", 1, 32'h00002001, 1);
        response("SLVERR data is unreliable", 32'hfaf6eee2, 2, 0, 0);
        response("OKAY final response still follows the error", 32'h8866bbaa, 0, 1, 0);
        stream_word("Zero-fill only the errored lanes", 1, 32'haa000000, 4'hf, 0);
        stream_word("One useful trailing byte", 1, 32'h000000bb, 4'h1, 1);
        completion("Report the first failing response", 1, 1, 2);

        request("Zero count emits no address", 32'h00001000, 0);
        completion("Accept empty request completion", 1, 0, 0);
        request("Range error emits no address", 32'hffffffff, 2);
        completion("Report rejected address range", 1, 2, 0);

        request("Request with an early RLAST", 32'h00003000, 8);
        address("Accept two beats before early RLAST", 1, 32'h00003000, 1);
        response("Early RLAST ends a malformed burst", 32'h44332211, 0, 1, 0);
        completion("Report early RLAST", 1, 3, 0);
        drive("No new request after the early RLAST");
        check_control(5'b00000);
        drive("Reset the halted DMA");
        rst_n = 0;
        check_control(5'b00000);
        #1 rst_n = 1;

        request("Request after reset with a missing RLAST", 32'h00003100, 8);
        address("Accept two beats before missing RLAST", 1, 32'h00003100, 1);
        response("First ordinary response creates a pending stream word", 32'h43322110, 0, 0, 0);
        response("Missing RLAST on final response leaves the existing word", 32'hccbbaa99, 0, 0, 1);
        check_stream(32'h43322110, 4'hf, 0);
        drive("Protocol error preserves the stalled word");
        check_control(5'b00011);
        check_stream(32'h43322110, 4'hf, 0);
        drive("Drain the already offered word");
        m_ready = 1;
        check_control(5'b00011);
        check_stream(32'h43322110, 4'hf, 0);
        completion("Report missing RLAST", 1, 3, 0);
        drive("No new request after the missing RLAST");
        check_control(5'b00000);

        $display("DMA_DIRECT_PASS controls=%0d status=%0d", checked_control, checked_status);
        $finish;
    end
endmodule
