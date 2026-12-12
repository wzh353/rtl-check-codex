`timescale 1ns/1ps
module window_tb;
    reg [3:0] addr;
    wire hit;
    wire [3:0] offset;
    address_window dut(.*);
    task check(input [3:0] a, input h, input [3:0] off);
        addr = a;
        #1;
        if ({hit,offset} !== {h,off}) $fatal(1,"address %0d returned hit=%b offset=%0d",a,hit,offset);
    endtask
    initial begin
        check(4,1,0);
        check(5,1,1);
        check(7,0,0);
        $display("WINDOW_PASS");
        $finish;
    end
endmodule
