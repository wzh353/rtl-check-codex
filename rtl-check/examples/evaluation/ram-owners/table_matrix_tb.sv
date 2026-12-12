`timescale 1ns/1ps
module table_matrix_tb;
    reg clk=0, wr_en=0, wr_shadow=0, rd_en=0;
    reg [6:0] wr_addr=0, rd_main=0, rd_shadow=0;
    reg [7:0] wr_data=0;
    wire [7:0] main_q, shadow_q;
    table_pair dut(.*);
    always #5 clk = !clk;

    reg [7:0] main_ref [0:127], shadow_ref [0:127];
    reg [7:0] expected_main, expected_shadow;
    reg checking=0;
    integer i, comparisons=0;

    task automatic cycle(input reg write_enable, select_shadow, input reg [6:0] wa,
                         input reg [7:0] data, input reg read_enable, input reg [6:0] ma, sa);
        @(negedge clk);
        wr_en=write_enable; wr_shadow=select_shadow; wr_addr=wa; wr_data=data;
        rd_en=read_enable; rd_main=ma; rd_shadow=sa;
        if (read_enable) begin
            expected_main=main_ref[ma];
            expected_shadow=shadow_ref[sa];
        end
        if (write_enable) begin
            if (select_shadow) shadow_ref[wa]=data;
            else main_ref[wa]=data;
        end
        @(posedge clk); #1;
        if (checking) begin
            if (main_q !== expected_main || shadow_q !== expected_shadow)
                $fatal(1,"table matrix step=%0d main[%0d]=%h/%h shadow[%0d]=%h/%h",
                       comparisons,ma,main_q,expected_main,sa,shadow_q,expected_shadow);
            comparisons=comparisons+2;
        end
    endtask

    initial begin
        for (i=0; i<128; i=i+1) begin
            cycle(1,0,i,i*43+7,0,0,0);
            cycle(1,1,i,i*59+13,0,0,0);
        end
        checking=1;
        for (i=0; i<128; i=i+1) begin
            cycle(1,0,i,~main_ref[i],1,i,127-i);
            cycle(1,1,127-i,~shadow_ref[127-i],1,i,127-i);
            cycle(0,0,0,0,0,127-i,i);
        end
        for (i=0; i<128; i=i+1) cycle(0,0,0,0,1,i,i*5+3);
        if (comparisons != 1024) $fatal(1,"Incomplete table sweep");
        $display("TABLE_MATRIX addresses=128 comparisons=%0d",comparisons);
        $display("TABLE_MATRIX_PASS"); $finish;
    end
endmodule
