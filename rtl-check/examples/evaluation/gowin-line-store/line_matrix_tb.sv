`timescale 1ns/1ps
module line_matrix_tb;
    reg bus_clk=0, wr_en=0, pixel_clk=0, pixel_en=0;
    reg [7:0] word_addr=0;
    reg [15:0] wr_data=0;
    reg [8:0] byte_addr=0;
    wire [7:0] pixel;
    line_store dut(.*);
    always #5 bus_clk=!bus_clk;
    initial begin #1; forever #7 pixel_clk=!pixel_clk; end

    reg [15:0] reference_words [0:255];
    reg [7:0] expected;
    integer writes=0, comparisons=0, i;
    task automatic store(input enable, input [7:0] addr, input [15:0] data);
        @(negedge bus_clk); word_addr=addr; wr_data=data; wr_en=enable;
        @(posedge bus_clk);
        if (enable) begin reference_words[addr]=data; writes=writes+1; end
        @(negedge bus_clk); wr_en=0;
    endtask
    task automatic sample(input enable, input [8:0] addr);
        reg [15:0] word_value;
        @(negedge pixel_clk); pixel_en=enable; byte_addr=addr;
        if (enable) begin
            word_value=reference_words[addr[8:1]];
            expected=addr[0] ? word_value[15:8] : word_value[7:0];
        end
        @(posedge pixel_clk); #1;
        if (pixel !== expected)
            $fatal(1,"pixel sample=%0d byte_addr=%0d enable=%b expected=%h actual=%h",
                   comparisons,addr,enable,expected,pixel);
        comparisons=comparisons+1;
    endtask
    initial begin
        for (i=0;i<256;i=i+1) store(1,i,(i*307+16'h47ad));
        for (i=0;i<512;i=i+1) begin
            sample(1,i*73);
            sample(0,(i*73)^9'h1ff);
        end
        fork
            begin : writer
                integer w;
                for (w=128;w<256;w=w+1) begin
                    store(1,w,~reference_words[w]);
                    store(0,w,~reference_words[w]);
                end
            end
            begin : reader
                integer r;
                for (r=0;r<256;r=r+1) sample(1,r);
            end
        join
        for (i=511;i>=0;i=i-1) sample(1,i);
        if (writes!=384 || comparisons!=1792) $fatal(1,"Incomplete line-store sweep");
        $display("LINE_MATRIX bytes=512 writes=%0d comparisons=%0d",writes,comparisons);
        $display("LINE_MATRIX_PASS"); $finish;
    end
endmodule
