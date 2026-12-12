`timescale 1ns/1ps
module pin_tb;
    reg clk=0;
    reg [0:0] data=0;
    wire [80:0] q;
    reg history[0:195];
    integer i,j;
    pin_test dut(.*);
    always #5 clk=!clk;
    initial begin
        for (i=0;i<196;i=i+1) begin
            @(negedge clk);
            data[0]=(i%7==0) ^ (i%11==2) ^ (i>=120);
            history[i]=data[0];
            @(posedge clk); #1;
            for(j=0;j<=80 && j<=i;j=j+1)
                if(q[j]!==history[i-j])
                    $fatal(1,"Shift delay mismatch bit=%0d edge=%0d",j,i);
        end
        $display("PIN_TEST_PASS");
        $finish;
    end
endmodule
