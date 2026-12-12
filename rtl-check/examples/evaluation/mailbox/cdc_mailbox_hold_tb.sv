`timescale 1ns/1ps

module cdc_mailbox_hold_tb;
    logic src_clk = 0, dst_clk = 0;
    logic src_rst_n = 0, dst_rst_n = 0;
    logic src_valid = 0, dst_ready = 0;
    logic [7:0] src_data = 0;
    wire src_ready, dst_valid;
    wire [7:0] dst_data;

    cdc_mailbox dut (.*);
    always #3 src_clk = ~src_clk;
    initial begin
        #2;
        forever #4 dst_clk = ~dst_clk;
    end

    initial begin
        repeat (3) @(negedge src_clk);
        src_rst_n = 1;
    end

    initial begin
        repeat (3) @(negedge dst_clk);
        #1;
        dst_rst_n = 1;
    end

    initial begin
        wait (src_rst_n && dst_rst_n);
        @(negedge src_clk);
        src_valid = 1;
        src_data = 8'he9;
        @(posedge src_clk);
        if (src_ready !== 1'b1) $fatal(1, "initial send must be accepted");
        @(negedge src_clk);
        src_valid = 0;
        src_data = 8'ha5;

        repeat (2) begin
            @(posedge dst_clk);
            #1;
            if (dst_valid !== 1'b0)
                $fatal(1, "destination exposed data before two request samples completed");
        end
        @(posedge dst_clk);
        #1;
        if (dst_valid !== 1'b1 || dst_data !== 8'he9)
            $fatal(1, "destination did not capture the latched word after synchronization");
        @(negedge dst_clk);
        dst_ready = 1;
        @(posedge dst_clk);
        #1;
        if (dst_valid !== 1'b0) $fatal(1, "consumed word must stop being valid");
        $display("VALIDATION_PASS");
        $finish;
    end

    initial #1000 $fatal(1, "independent mailbox check timed out");
endmodule
