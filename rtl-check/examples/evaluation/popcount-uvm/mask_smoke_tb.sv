`timescale 1ns/1ps
module mask_smoke_tb;
    reg [15:0] mask;
    wire [4:0] count;
    wire empty, one_hot;
    mask_count dut(.*);
    initial begin
        mask = 16'h0004;
        #1;
        if (count !== 5'd1 || empty !== 0 || one_hot !== 1)
            $fatal(1, "single low lane mismatch");
        $display("SMOKE_PASS");
        $finish;
    end
endmodule
