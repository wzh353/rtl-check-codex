`timescale 1ns/1ps
module ram_no_change_tb;
    logic clk = 0;
    initial begin #1; forever #5 clk = ~clk; end
    logic rst_n = 0, wr_en = 0, rd_en = 0;
    logic [1:0] wr_addr = 0, wr_mask = 0, rd_addr = 0;
    logic [15:0] wr_data = 0;
    wire rsp_valid;
    wire [15:0] rsp_data;
    ram_no_change dut (.*);

    event driven, checked;
    reg [8*96-1:0] scene;
    logic [2:0] expected_queue = '0;
    logic [15:0] expected_words [0:2];
    integer edges = 0, responses = 0;
    localparam logic [20:0] NO_WRITE = 0;
    localparam logic [2:0] NO_READ = 0;

    function automatic [20:0] w(input logic [1:0] address, mask, input logic [15:0] data);
        return {1'b1,address,mask,data};
    endfunction
    function automatic [2:0] r(input logic [1:0] address);
        return {1'b1,address};
    endfunction

    task automatic step(input [8*96-1:0] label, input logic [20:0] write_cmd, input logic [2:0] read_cmd,
                        input logic [15:0] captured = '0, input logic reset_n = 1);
        @(negedge clk);
        scene = label;
        rst_n = reset_n;
        {wr_en,wr_addr,wr_mask,wr_data} = write_cmd;
        {rd_en,rd_addr} = read_cmd;
        ->driven;
        @(posedge clk);
        if (rsp_valid !== expected_queue[2] || (expected_queue[2] && rsp_data !== expected_words[2]))
            $fatal(1, "%0s expected valid=%b data=%h actual valid=%b data=%h",
                   scene, expected_queue[2], expected_words[2], rsp_valid, rsp_data);
        ->checked;
        edges++;
        if (rsp_valid) responses++;
        #1;
        expected_queue = reset_n ? {expected_queue[1:0],rd_en} : '0;
        expected_words[2] = expected_words[1];
        expected_words[1] = expected_words[0];
        expected_words[0] = captured;
    endtask

    initial begin
        step("Initialize the read output latch", NO_WRITE, NO_READ, '0, 0);
        step("First collision preserves the reset output", w(0,2'b11,16'h1234), r(0), 16'h5aa5);
        step("Another address also retains the reset output", w(1,2'b11,16'h12ee), r(1), 16'h5aa5);
        step("Write word three for the ambiguous collision case", w(3,2'b11,16'habcc), NO_READ);
        step("Capture word zero before it has retired", NO_WRITE, r(0), 16'h1234);
        step("Collision at word one holds the pending read of zero", w(1,2'b01,16'h99bb), r(1), 16'h1234);
        step("A second collision keeps the same capture while memory changes", w(0,2'b10,16'hab00), r(0), 16'h1234);
        step("Read the committed masked update of word one", NO_WRITE, r(1), 16'h12bb);
        step("All-zero mask permits reading updated word zero", w(0,2'b00,16'hffff), r(0), 16'hab34);
        step("Both outcomes of a possible collision give the same word", w(2'bx0,2'b10,16'h9977), r(0), 16'hab34);
        step("The held and new words agree only in the high byte", w(3,2'b0x,16'hbbaa), r(3), 16'habcc);
        step("A definite collision holds that partially known value", w(2,2'b11,16'h4455), r(2), 16'habcc);
        step("A new noncolliding read restores known data", NO_WRITE, r(1), 16'h12bb);
        step("Collision preserves the read of word one", w(1,2'b11,16'hab54), r(1), 16'h12bb);
        step("Later read observes the new word one", NO_WRITE, r(1), 16'hab54);
        repeat (3)
            step("Retire queued responses", NO_WRITE, NO_READ);
        step("Reset the output latch while retaining memory", NO_WRITE, NO_READ, '0, 0);
        step("Collision after reset uses the reset word", w(3,2'b11,16'hc3d4), r(3), 16'h5aa5);
        step("Read the word committed by the collision", NO_WRITE, r(3), 16'hc3d4);
        step("The read output reset leaves old storage intact", NO_WRITE, r(0), 16'hab34);
        repeat (3)
            step("Retire responses after reset", NO_WRITE, NO_READ);
        $display("NO_CHANGE_PASS edges=%0d responses=%0d", edges, responses);
        $finish;
    end
endmodule
