`timescale 1ns/1ps
module frame_history_tb;
    reg clk=0, rst_n=0, m_ready=0;
    reg [1:0] s_valid=0, s_last=0;
    reg [7:0] s0_data=0, s1_data=0;
    wire [1:0] s_ready;
    wire m_valid, m_src, m_last;
    wire [7:0] m_data;
    frame_arb dut(.*);
    always #5 clk=!clk;

    // The ledger advances only on a sampled transfer. It keeps the owner of
    // the open packet separately from a beat that has only been presented.
    integer history, cycle, p, expected_src, packet, last_completed, held_src;
    integer sent[0:1];
    integer total=0, gaps=0, blocked_tails=0, disputed=0, frames=0;
    reg [1:0] offered, should_accept;
    reg [8:0] held_word;
    reg expect_valid;
    function automatic [8:0] word(input integer port, seqno, schedule);
        reg last;
        if ((port ^ schedule) & 1) last=(seqno==0 || seqno==3 || seqno==5);
        else last=(seqno==1 || seqno==2 || seqno==5);
        word={last,port[0],schedule[2:0],seqno[3:0]};
    endfunction
    initial begin
        for (history=0;history<128;history=history+1) begin
            @(negedge clk); rst_n=0; s_valid=0; m_ready=0;
            @(posedge clk);
            sent[0]=0; sent[1]=0; packet=-1; held_src=-1; last_completed=-1; offered=0;
            for (cycle=0;cycle<100 && (sent[0]<6 || sent[1]<6);cycle=cycle+1) begin
                @(negedge clk); rst_n=1;
                for (p=0;p<2;p=p+1) begin
                    if (sent[p]<6 && (history[(cycle+3*p)%7] || cycle%4==p)) offered[p]=1;
                end
                s_valid=offered;
                {s_last[0],s0_data}=word(0,sent[0],history);
                {s_last[1],s1_data}=word(1,sent[1],history);
                m_ready=history[(cycle+2)%7] || cycle%4==3;
                @(posedge clk);
                if (held_src>=0 && {m_valid,m_src,m_last,m_data} !== {1'b1,held_src[0],held_word})
                    $fatal(1,"presented beat changed history=%0d cycle=%0d",history,cycle);
                if (held_src>=0) expected_src=held_src;
                else if (packet>=0) expected_src=packet;
                else if (s_valid==2'b11) begin expected_src=(last_completed==0)?1:0; disputed=disputed+1; end
                else expected_src=s_valid[1]?1:0;
                expect_valid=s_valid[expected_src];
                if (m_valid !== expect_valid) $fatal(1,"unexpected offer in frame history=%0d cycle=%0d",history,cycle);
                if (expect_valid && (m_src !== expected_src[0] || {m_last,m_data} !== word(expected_src,sent[expected_src],history)))
                    $fatal(1,"interleaved or misordered beat history=%0d cycle=%0d",history,cycle);
                should_accept=(expect_valid && m_ready)?(expected_src==1?2'b10:2'b01):0;
                if ((s_ready & s_valid) !== should_accept) $fatal(1,"input/output accounting mismatch");
                if (packet>=0 && !expect_valid && s_valid[1-expected_src]) gaps=gaps+1;
                if (expect_valid && !m_ready && m_last && s_valid[1-expected_src]) blocked_tails=blocked_tails+1;
                held_src=-1;
                if (expect_valid && !m_ready) begin held_src=expected_src; held_word={m_last,m_data}; end
                if (should_accept!=0) begin
                    sent[expected_src]=sent[expected_src]+1;
                    offered[expected_src]=0;
                    total=total+1;
                    if (m_last) begin last_completed=expected_src; packet=-1; frames=frames+1; end
                    else packet=expected_src;
                end
            end
            if (sent[0]!=6 || sent[1]!=6 || packet>=0) $fatal(1,"history did not drain both streams");
        end
        if (total!=1536 || frames!=768 || gaps==0 || blocked_tails==0 || disputed==0) $fatal(1,"missing required frame history");
        $display("HISTORIES 128 BEATS %0d FRAMES %0d GAPS %0d BLOCKED_TAILS %0d CONTESTED %0d",total,frames,gaps,blocked_tails,disputed);
        $display("HISTORY_PASS"); $finish;
    end
endmodule
