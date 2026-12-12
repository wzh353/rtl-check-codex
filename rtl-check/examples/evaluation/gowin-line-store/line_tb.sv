`timescale 1ns/1ps
module line_tb;
    reg bus_clk=0, wr_en=0, pixel_clk=0, pixel_en=0;
    reg [7:0] word_addr=0;
    reg [15:0] wr_data=0;
    reg [8:0] byte_addr=0;
    wire [7:0] pixel;
    integer driven=0, checked=0;
    string scene;
    reg [7:0] expected;
    line_store dut(.*);
    always #5 bus_clk=!bus_clk;
    initial begin #1; forever #7 pixel_clk=!pixel_clk; end
    task automatic store(input [7:0] addr, input [15:0] data);
        @(negedge bus_clk); wr_en=1; word_addr=addr; wr_data=data;
        @(negedge bus_clk); wr_en=0;
    endtask
    task automatic sample(input string name, input enable, input [8:0] addr, input [7:0] wanted);
        @(negedge pixel_clk); pixel_en=enable; byte_addr=addr;
        scene=name; expected=wanted; driven=driven+1;
        @(posedge pixel_clk); #1;
        if (pixel !== expected)
            $fatal(1,"%s expected=%h actual=%h",scene,expected,pixel);
        checked=checked+1;
    endtask
    initial begin
        store(8'h1b,16'h85c3);
        store(8'h9b,16'h7a16);
        sample("Low byte",1,9'h036,8'hc3);
        sample("High byte",1,9'h037,8'h85);
        sample("Disabled read holds the selected byte",0,9'h136,8'h85);
        sample("Upper address low byte",1,9'h136,8'h16);
        sample("Upper address high byte",1,9'h137,8'h7a);
        #1; $display("LINE_PASS"); $finish;
    end
endmodule
