`timescale 1ns/1ps
module frame_observer;
    time drove_at;
    string expected;
    function automatic [7:0] ready_bit(input bit active, accepted);
        if (!active) ready_bit="?";
        else ready_bit=accepted ? "1" : "0";
    endfunction
    initial $display("RTL_WAVE_SEED|none");
    always @(frame_arb_tb.drove) begin
        drove_at=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_last=%b,s0_data=%b,s1_data=%b,m_ready=%b",
            drove_at,frame_arb_tb.rst_n,frame_arb_tb.s_valid,frame_arb_tb.s_last,
            frame_arb_tb.s0_data,frame_arb_tb.s1_data,frame_arb_tb.m_ready);
    end
    always @(frame_arb_tb.checked) begin
        if (frame_arb_tb.exp_valid)
            expected=$sformatf("m_valid=1,m_src=%b,m_last=%b,m_data=%b",frame_arb_tb.exp_src,frame_arb_tb.exp_last,frame_arb_tb.exp_data);
        else expected="m_valid=0";
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|offer|%s,s_ready=%c%c|m_valid=%b,m_src=%b,m_last=%b,m_data=%b,s_ready=%b",
            drove_at,$simtime(),frame_arb_tb.scene,expected,
            ready_bit(frame_arb_tb.s_valid[1],frame_arb_tb.accepted[1]),ready_bit(frame_arb_tb.s_valid[0],frame_arb_tb.accepted[0]),
            frame_arb_tb.m_valid,frame_arb_tb.m_src,frame_arb_tb.m_last,frame_arb_tb.m_data,frame_arb_tb.s_ready);
    end
endmodule
