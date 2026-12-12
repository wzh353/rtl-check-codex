`timescale 1ns/1ps
module frame_arb_tb;
    reg clk=0, rst_n=0, m_ready=0;
    reg [1:0] s_valid=0, s_last=0;
    reg [7:0] s0_data=0, s1_data=0;
    wire [1:0] s_ready;
    wire m_valid, m_src, m_last;
    wire [7:0] m_data;
    frame_arb dut(.*);
    always #5 clk = !clk;
    string scene;
    reg exp_valid, exp_src, exp_last;
    reg [7:0] exp_data;
    reg [1:0] accepted;
    integer beats=0;
    bit gap, tail;
    event drove, checked;

    task automatic sample(input string label, input [1:0] offers, lasts,
        input [7:0] a, b, input bit take, valid, src, last, input [7:0] data);
        @(negedge clk);
        rst_n=1;
        {s_valid,s_last,s0_data,s1_data,m_ready} = {offers,lasts,a,b,take};
        -> drove;
        @(posedge clk);
        scene=label;
        {exp_valid,exp_src,exp_last,exp_data}={valid,src,last,data};
        accepted=(valid && take) ? (src ? 2'b10 : 2'b01) : 2'b00;
        -> checked;
        if ((s_valid & s_ready) !== accepted || m_valid !== exp_valid ||
            (exp_valid && {m_src,m_last,m_data} !== {exp_src,exp_last,exp_data})) begin
            if (!exp_valid && m_valid !== exp_valid) $fatal(1,"%0s expected_valid=0 actual_valid=%b actual_src=%b",scene,m_valid,m_src);
            if (m_valid !== exp_valid || (exp_valid && {m_src,m_last,m_data} !== {exp_src,exp_last,exp_data}))
                $fatal(1,"%0s expected_valid=%b actual_valid=%b expected_src=%b actual_src=%b",scene,exp_valid,m_valid,exp_src,m_src);
            $fatal(1,"%0s input transfer differs from expected %b",scene,accepted);
        end
        if (accepted!=0) beats=beats+1;
    endtask

    initial begin
        gap=$test$plusargs("GAP") || $test$plusargs("BOUNDARY");
        tail=$test$plusargs("STALLED_LAST") || $test$plusargs("BOUNDARY");
        sample("A starts frame", 2'b11,2'b10,8'h31,8'hc1,1,1,0,0,8'h31);
        if (gap) begin
            sample("A gap B waiting",2'b10,2'b10,8'h55,8'hc1,1,0,0,0,0);
            sample("A still idle",   2'b10,2'b11,8'h66,8'hc1,1,0,0,0,0);
        end
        if (tail) begin
            sample("A last stalled", 2'b11,2'b11,8'h32,8'hc1,0,1,0,1,8'h32);
            sample("A last held",    2'b11,2'b11,8'h32,8'hc1,0,1,0,1,8'h32);
        end
        sample("A last accepted",    2'b11,2'b11,8'h32,8'hc1,1,1,0,1,8'h32);
        sample("B wins next frame",  2'b11,2'b11,8'h41,8'hc1,1,1,1,1,8'hc1);
        sample("A one beat frame",   2'b01,2'b01,8'h41,8'h77,1,1,0,1,8'h41);
        sample("idle",               2'b00,2'b00,8'hff,8'hff,1,0,0,0,0);
        if (beats!=4) $fatal(1,"expected four transfers");
        $display("FRAME beats=%0d gap=%0d tail_stall=%0d",beats,gap,tail);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
