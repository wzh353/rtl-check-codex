`timescale 1ns/1ps
module table_tb;
    reg clk=0, wr_en=0, wr_shadow=0, rd_en=0;
    reg [6:0] wr_addr=0, rd_main=0, rd_shadow=0;
    reg [7:0] wr_data=0;
    wire [7:0] main_q, shadow_q;
    table_pair dut(.*);
    always #5 clk = !clk;
    task automatic transfer(input reg wr, shadow, input reg [6:0] wa, input reg [7:0] d,
                            input reg rd, input reg [6:0] ma, sa);
        @(negedge clk);
        wr_en=wr; wr_shadow=shadow; wr_addr=wa; wr_data=d;
        rd_en=rd; rd_main=ma; rd_shadow=sa;
        @(posedge clk); #1;
    endtask
    task automatic check_pair(input reg [7:0] m, s);
        if (main_q !== m || shadow_q !== s)
            $fatal(1,"Independent tables expected %h/%h read %h/%h", m,s,main_q,shadow_q);
    endtask
    initial begin
        transfer(1,0,7'h25,8'h36,0,0,0);
        transfer(1,1,7'h63,8'hb4,0,0,0);
        transfer(0,0,0,0,1,7'h25,7'h63); check_pair(8'h36,8'hb4);
        transfer(1,0,7'h25,8'hc9,1,7'h25,7'h63); check_pair(8'h36,8'hb4);
        transfer(1,1,7'h63,8'h4b,0,0,0); check_pair(8'h36,8'hb4);
        transfer(0,0,0,0,1,7'h25,7'h63); check_pair(8'hc9,8'h4b);
        $display("PAIR_PASS"); $finish;
    end
endmodule
