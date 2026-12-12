`timescale 1ns/1ps
module bcd_exhaustive_tb;
    reg [7:0] a,b;
    reg carry_in;
    wire [7:0] sum;
    wire carry_out;
    integer x,y,c,total,checked,hundreds;
    reg [8:0] expected;
    bcd_add dut(.*);
    function automatic [7:0] pack_decimal(input integer value);
        pack_decimal = ((value / 10) << 4) | (value % 10);
    endfunction
    initial begin
        checked=0; hundreds=0;
        for (x=0;x<100;x=x+1)
            for (y=0;y<100;y=y+1)
                for (c=0;c<=1;c=c+1) begin
                    a=pack_decimal(x); b=pack_decimal(y); carry_in=c[0]; #1;
                    total=x+y+c;
                    expected={total>=100,pack_decimal(total%100)};
                    if ({carry_out,sum} !== expected)
                        $fatal(1,"%0d + %0d + %0d expected %03h measured %b:%02h",x,y,c,expected,carry_out,sum);
                    checked=checked+1; hundreds=hundreds+carry_out;
                end
        if (checked!=20000 || hundreds!=10000) $fatal(1,"Incomplete decimal input campaign");
        $display("BCD_EXHAUSTIVE vectors=%0d hundreds=%0d",checked,hundreds);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
