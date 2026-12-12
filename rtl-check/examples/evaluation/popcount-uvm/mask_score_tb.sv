`timescale 1ns/1ps
module mask_score_tb;
    import uvm_pkg::*;
    reg [15:0] mask;
    wire [4:0] count;
    wire empty, one_hot;
    mask_count dut(.*);
    uvm_report_server server;

    task automatic score(input bit [15:0] pattern);
        int expected;
        mask = pattern;
        #1;
        expected = $countones(pattern);
        if (count !== expected[4:0])
            uvm_report_error("COUNT", $sformatf("mask=%h expected count=%0d observed=%0d", pattern, expected, count), UVM_NONE, `__FILE__, `__LINE__);
        if (empty !== (expected == 0))
            uvm_report_error("EMPTY", $sformatf("mask=%h expected empty=%0b observed=%b", pattern, expected == 0, empty), UVM_NONE, `__FILE__, `__LINE__);
        if (one_hot !== (expected == 1))
            uvm_report_error("ONEHOT", $sformatf("mask=%h expected one_hot=%0b observed=%b", pattern, expected == 1, one_hot), UVM_NONE, `__FILE__, `__LINE__);
    endtask

    initial begin
        score(16'h0000);
        score(16'h8000);
        score(16'hffff);
        score(16'h8001);
        score(16'h5555);
        score(16'haaaa);
        server = uvm_report_server::get_server();
        server.summarize();
        $display("SCOREBOARD_DONE");
        $finish;
    end
endmodule
