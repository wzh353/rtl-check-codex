`timescale 1ns/1ps
module alu_exhaustive_tb;
    reg [7:0] a, b;
    reg sub, carry_in;
    wire [7:0] result;
    wire carry_out, overflow, negative, zero;
    binary_alu dut(.*);
    integer x, y, mode, ci, ux, sx, sy, math_value, checked, carries, overflows;
    reg [7:0] expected_byte;
    reg expected_carry, expected_overflow;

    initial begin
        checked=0; carries=0; overflows=0;
        for (mode=0;mode<2;mode=mode+1)
            for (ci=0;ci<2;ci=ci+1)
                for (x=0;x<256;x=x+1)
                    for (y=0;y<256;y=y+1) begin
                        a=x; b=y; sub=mode; carry_in=ci; #1;
                        sx=x < 128 ? x : x-256;
                        sy=y < 128 ? y : y-256;
                        if (mode) begin
                            ux=x-y-(1-ci); math_value=sx-sy-(1-ci);
                            expected_carry=(ux>=0);
                        end else begin
                            ux=x+y+ci; math_value=sx+sy+ci;
                            expected_carry=(ux>255);
                        end
                        expected_byte=ux[7:0];
                        expected_overflow=(math_value < -128 || math_value > 127);
                        if ({result,carry_out,overflow,negative,zero} !==
                            {expected_byte,expected_carry,expected_overflow,expected_byte[7],(expected_byte==0)})
                            $fatal(1,"sub=%0d ci=%0d a=%02h b=%02h result=%02h C=%b V=%b N=%b Z=%b signed_total=%0d unsigned_total=%0d",
                                   mode,ci,a,b,result,carry_out,overflow,negative,zero,math_value,ux);
                        checked=checked+1; carries=carries+carry_out; overflows=overflows+overflow;
                    end
        if (checked!=262144 || carries!=131072 || overflows!=65536) $fatal(1,"Incomplete flag coverage");
        $display("ALU_EXHAUSTIVE vectors=%0d carry=%0d overflow=%0d",checked,carries,overflows);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
