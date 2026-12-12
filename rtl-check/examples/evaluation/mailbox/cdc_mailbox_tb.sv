`timescale 1ns/1ps

module cdc_mailbox_tb;
    localparam integer WORDS = 12;
    logic src_clk = 0, dst_clk = 0;
    logic src_rst_n = 0, dst_rst_n = 0;
    logic src_valid = 0, dst_ready = 0;
    logic [7:0] src_data = 0;
    wire src_ready, dst_valid;
    wire [7:0] dst_data;
    integer sent = 0, received = 0, dst_cycle = 0;
    logic stalled = 0;
    logic [7:0] stalled_data;

    cdc_mailbox dut (.*);

    function automatic [7:0] word_at(input integer index);
        return 8'(index * 53) ^ 8'ha9;
    endfunction

    initial begin
        if ($test$plusargs("SLOW_SOURCE")) forever #7 src_clk = ~src_clk;
        else forever #3 src_clk = ~src_clk;
    end

    initial begin
        #1;
        if ($test$plusargs("SLOW_SOURCE")) forever #3 dst_clk = ~dst_clk;
        else forever #5 dst_clk = ~dst_clk;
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

    always @(negedge dst_clk) begin
        if (dst_rst_n) begin
            dst_cycle = dst_cycle + 1;
            dst_ready = dst_cycle % 13 >= 8;
        end
    end

    always @(posedge dst_clk) begin
        if (dst_rst_n) begin
            if (stalled && (dst_valid !== 1'b1 || dst_data !== stalled_data))
                $fatal(1, "destination changed a stalled word expected=%02h actual=%02h", stalled_data, dst_data);
            stalled = dst_valid && !dst_ready;
            stalled_data = dst_data;
            if (dst_ready && dst_valid) begin
                if (received >= sent || dst_data !== word_at(received))
                    $fatal(1, "destination transfer mismatch sent=%0d received=%0d expected=%02h actual=%02h",
                           sent, received, word_at(received), dst_data);
                received = received + 1;
            end
        end
    end

    initial begin
        wait (src_rst_n && dst_rst_n);
        @(negedge src_clk);
        for (integer word_index = 0; word_index < WORDS; word_index = word_index + 1) begin
            src_valid = 1;
            src_data = word_at(word_index);
            do @(posedge src_clk); while (src_ready !== 1'b1);
            if (sent != received)
                $fatal(1, "source accepted while an earlier word was pending sent=%0d received=%0d", sent, received);
            sent = sent + 1;
            @(negedge src_clk);
        end
        src_valid = 0;
        wait (received == WORDS);
        repeat (16) @(negedge dst_clk);
        $display("mailbox sent=%0d received=%0d slow_source=%0d", sent, received, $test$plusargs("SLOW_SOURCE"));
        $display("RTL_CHECK_PASS");
        $finish;
    end

    initial #50000 $fatal(1, "mailbox did not finish sent=%0d received=%0d", sent, received);
endmodule
