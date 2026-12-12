`timescale 1ns/1ps
module priority_pairs_tb;
    reg [3:0] requests;
    wire valid;
    wire [1:0] index;
    integer first, second;
    priority_select dut (.*);

    task automatic check_mask(input [3:0] mask);
        integer bit_index;
        reg [1:0] expected_index;
        begin
            requests = mask;
            #1;
            expected_index = 0;
            for (bit_index = 3; bit_index >= 0; bit_index = bit_index - 1)
                if (mask[bit_index]) expected_index = bit_index[1:0];
            if (valid !== (mask != 0) || index !== expected_index)
                $fatal(1, "bad grant for %b", mask);
        end
    endtask

    initial begin
        for (first = 0; first < 16; first = first + 1)
            for (second = 0; second < 16; second = second + 1) begin
                check_mask(first[3:0]);
                check_mask(second[3:0]);
            end
        $display("CHECKED_PRIORITY_MASK_PAIRS 256");
        $display("PRIORITY_PAIRS_PASS");
        $finish;
    end
endmodule
