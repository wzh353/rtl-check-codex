`timescale 1ns/1ps
module mask_exhaustive_tb;
    reg [15:0] mask;
    wire [4:0] count;
    wire empty, one_hot;
    mask_count dut(.*);
    integer i, remaining, n;
    initial begin
        for (i = 0; i < 65536; i = i + 1) begin
            mask = i[15:0];
            #1;
            remaining = i;
            n = 0;
            while (remaining != 0) begin
                remaining = remaining & (remaining - 1);
                n = n + 1;
            end
            if ({count,empty,one_hot} !== {n[4:0], i == 0, n == 1})
                $fatal(1, "mask=%h population=%0d flags=%b%b count=%d", mask, n, empty, one_hot, count);
        end
        $display("MASKS_CHECKED 65536");
        $display("EXHAUSTIVE_PASS");
        $finish;
    end
endmodule
