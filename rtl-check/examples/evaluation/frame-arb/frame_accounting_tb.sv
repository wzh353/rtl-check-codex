`timescale 1ns/1ps
// This checker verifies each input sequence and its last bits at the output.
// It deliberately permits any interleaving of those two sequences.
module frame_accounting_tb;
    reg clk=0, rst_n=0, m_ready=1;
    reg [1:0] s_valid=0, s_last=0;
    reg [7:0] s0_data=0, s1_data=0;
    wire [1:0] s_ready;
    wire m_valid, m_src, m_last;
    wire [7:0] m_data;
    frame_arb dut(.*);
    always #5 clk = !clk;
    integer sent[0:1], received[0:1], cycle, p;
    function automatic [8:0] item(input integer port, input integer index);
        item={index==1 || index==2 || index==5, 8'(8'h30+port*64+index)};
    endfunction
    initial begin
        for (p=0;p<2;p=p+1) begin sent[p]=0; received[p]=0; end
        for (cycle=0;cycle<16;cycle=cycle+1) begin
            @(negedge clk);
            rst_n=1;
            s_valid={sent[1]<6,sent[0]<6};
            {s_last[0],s0_data}=item(0,sent[0]);
            {s_last[1],s1_data}=item(1,sent[1]);
            @(posedge clk);
            if (m_valid && m_ready) begin
                if ((m_src !== 1'b0 && m_src !== 1'b1) || received[m_src]>=6 ||
                    {m_last,m_data} !== item(m_src,received[m_src])) $fatal(1,"per-source sequence mismatch");
                received[m_src]=received[m_src]+1;
            end
            for (p=0;p<2;p=p+1) if (s_valid[p] && s_ready[p]) sent[p]=sent[p]+1;
        end
        if (sent[0]!=6 || sent[1]!=6 || received[0]!=6 || received[1]!=6) $fatal(1,"incomplete accounting");
        $display("ACCOUNTING source0=6 source1=6");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
