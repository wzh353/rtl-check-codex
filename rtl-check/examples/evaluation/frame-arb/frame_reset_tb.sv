`timescale 1ns/1ps
module frame_reset_tb;
    reg clk=0, rst_n=0, m_ready=0;
    reg [1:0] s_valid=0, s_last=0;
    reg [7:0] s0_data=8'h11, s1_data=8'h90;
    wire [1:0] s_ready;
    wire m_valid, m_src, m_last;
    wire [7:0] m_data;
    frame_arb dut(.*);
    always #5 clk=!clk;
    initial begin
        @(negedge clk); rst_n=1; m_ready=1; s_valid=2'b10;
        @(posedge clk);
        if ({m_valid,m_src,m_last,m_data} !== {3'b110,8'h90}) $fatal(1,"source 1 frame did not start");
        @(negedge clk); s_valid=2'b11; s_last=2'b11; s1_data=8'h91; m_ready=0;
        @(posedge clk);
        if ({m_valid,m_src,m_last,m_data} !== {3'b111,8'h91}) $fatal(1,"missing source 1 stalled tail");
        @(negedge clk); rst_n=0;
        @(posedge clk); // abandon the open frame
        @(negedge clk); rst_n=1; m_ready=1; s0_data=8'h52; s1_data=8'h69;
        @(posedge clk);
        if ({m_valid,m_src,m_last,m_data} !== {3'b101,8'h52} || (s_valid & s_ready)!==2'b01)
            $fatal(1,"partial packet ownership or priority survived reset");
        $display("RESET_PASS"); $finish;
    end
endmodule
