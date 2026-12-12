`timescale 1ns/1ps
module crc_matrix_tb;
    reg clk=0,rst_n=0,start=0,enable=0;
    reg [7:0] data=0;
    wire [7:0] crc;
    crc8_stream dut(.*);
    always #5 clk=~clk;
    reg [7:0] expected=0;
    reg [7:0] table_crc[0:255];
    integer i,j,k,steps=0,seed;
    reg [15:0] dividend;
    task automatic tick(input bit reset_n, fresh, accept, input [7:0] value);
        @(negedge clk); {rst_n,start,enable,data}={reset_n,fresh,accept,value};
        if (!reset_n) expected=0;
        else begin
            if (fresh) expected=0;
            if (accept) expected=table_crc[expected ^ value];
        end
        @(posedge clk); #1; steps=steps+1;
        if (crc!==expected) $fatal(1,"CRC step %0d reset=%b start=%b en=%b byte=%h expected=%h actual=%h",steps,rst_n,start,enable,data,expected,crc);
    endtask
    initial begin
        if (!$value$plusargs("CRC_SEED=%d",seed)) seed=37;
        for(i=0;i<256;i=i+1) begin
            dividend=i<<8;
            for(k=15;k>=8;k=k-1)
                if (dividend[k]) dividend=dividend ^ (16'h107 << (k-8));
            table_crc[i]=dividend[7:0];
        end
        tick(0,1,1,8'hff);
        for(i=0;i<256;i=i+1) begin
            // Multiplication by an odd integer permutes all 256 possible second bytes.
            for(j=0;j<256;j=j+1) begin
                tick(1,1,1,i[7:0]);
                tick(1,0,0,i+j+seed);
                tick(1,0,1,j*17+seed);
            end
            tick(1,1,0,~i);
            tick(1,0,1,i);
            tick(0,1,1,~i);
        end
        if(steps!=197377) $fatal(1,"incomplete CRC campaign");
        $display("CRC_MATRIX seed=%0d pairs=65536 steps=%0d",seed,steps);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
