`timescale 1ns/1ps
module window_history_tb;
    reg [5:0] addr;
    wire hit_top, hit_mid;
    wire [5:0] off_top, off_mid;
    address_window #(.AW(6), .BASE(61), .WORDS(5)) upper(addr,hit_top,off_top);
    address_window #(.AW(6), .BASE(19), .WORDS(4)) middle(addr,hit_mid,off_mid);
    integer i;
    initial begin
        for (i=0; i<64; i=i+1) begin
            addr=i;
            #1;
            if (hit_top !== (i>=61) || off_top !== (i>=61 ? i-61 : 0))
                $fatal(1,"upper aperture at address %0d",i);
            if (hit_mid !== (i>=19 && i<=22) || off_mid !== (i>=19 && i<=22 ? i-19 : 0))
                $fatal(1,"middle aperture at address %0d",i);
        end
        $display("WINDOW_HISTORY addresses=64 maps=2 checks=128");
        $display("WINDOW_HISTORY_PASS");
        $finish;
    end
endmodule
