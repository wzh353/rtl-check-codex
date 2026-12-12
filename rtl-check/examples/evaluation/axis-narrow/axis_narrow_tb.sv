`timescale 1ns/1ps
module axis_narrow_tb;
    reg clk=0, rst_n=0, s_valid=0, s_last=0, m_ready=0;
    reg [15:0] s_data=0;
    reg [1:0] s_keep=0;
    wire s_ready, m_valid, m_keep, m_last;
    wire [7:0] m_data;
    axis_narrow dut(.*);
    always #5 clk = ~clk;

    string scene;
    reg exp_ready, exp_valid, exp_keep, exp_last;
    reg [7:0] exp_data;
    event drove, checked;

    task automatic cycle(input string label, input bit offer, input [15:0] word,
                         input [1:0] keep, input bit last, take, ready, valid, kept, final_byte,
                         input [7:0] data);
        @(negedge clk);
        rst_n = 1;
        {s_valid, s_data, s_keep, s_last, m_ready} = {offer, word, keep, last, take};
        -> drove;
        @(posedge clk);
        {exp_ready, exp_valid, exp_keep, exp_last, exp_data} = {ready, valid, kept, final_byte, data};
        scene = label;
        -> checked;
        if ({s_ready, m_valid} !== {exp_ready, exp_valid})
            $fatal(1,"%s expected ready=%b valid=%b actual ready=%b valid=%b",scene,exp_ready,exp_valid,s_ready,m_valid);
        if (exp_valid && ({m_keep, m_last} !== {exp_keep, exp_last} || (exp_keep && m_data !== exp_data)))
            $fatal(1,"%s expected keep=%b last=%b data=%02h actual keep=%b last=%b data=%02h",
                   scene,exp_keep,exp_last,exp_data,m_keep,m_last,m_data);
    endtask

    initial begin
        if ($test$plusargs("MASKED_ENDS")) begin
            cycle("accept low-byte tail", 1, 16'hzz3e, 2'b01, 1, 1, 1, 0, 0, 0, 0);
            if ($test$plusargs("PRESSURE")) begin
                cycle("stall low-byte tail", 0, 0, 0, 0, 0, 0, 1, 1, 1, 8'h3e);
                cycle("hold low-byte tail", 0, 0, 0, 0, 0, 0, 1, 1, 1, 8'h3e);
            end
            cycle("retire low-byte tail", 0, 0, 0, 0, 1, 0, 1, 1, 1, 8'h3e);
            cycle("accept high-byte tail", 1, 16'h7cxx, 2'b10, 1, 1, 1, 0, 0, 0, 0);
            cycle("retire high-byte tail", 0, 0, 0, 0, 1, 0, 1, 1, 1, 8'h7c);
        end else begin
            cycle("accept full-width tail", 1, 16'hc5a1, 2'b11, 1, 1, 1, 0, 0, 0, 0);
            if ($test$plusargs("PRESSURE")) begin
                cycle("stall first byte", 0, 0, 0, 0, 0, 0, 1, 1, 0, 8'ha1);
                cycle("hold first byte", 0, 0, 0, 0, 0, 0, 1, 1, 0, 8'ha1);
            end
            cycle("retire first byte", 0, 0, 0, 0, 1, 0, 1, 1, 0, 8'ha1);
            cycle("retire second byte", 0, 0, 0, 0, 1, 0, 1, 1, 1, 8'hc5);
        end
        cycle("idle after packet", 0, 0, 0, 0, 1, 1, 0, 0, 0, 0);
        $display("AXIS_NARROW_PASS");
        $finish;
    end
endmodule
