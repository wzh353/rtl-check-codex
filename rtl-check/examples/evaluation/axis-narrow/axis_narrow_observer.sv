`timescale 1ns/1ps
module axis_narrow_observer;
    time drove_at;
    initial $display("RTL_WAVE_SEED|none");

    always @(axis_narrow_tb.drove) begin
        drove_at=$simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,s_valid=%b,s_data=%b,s_keep=%b,s_last=%b,m_ready=%b",
                 drove_at,axis_narrow_tb.rst_n,axis_narrow_tb.s_valid,axis_narrow_tb.s_data,
                 axis_narrow_tb.s_keep,axis_narrow_tb.s_last,axis_narrow_tb.m_ready);
    end

    always @(axis_narrow_tb.checked) begin
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|s_ready=%b,m_valid=%b|s_ready=%b,m_valid=%b",
                 drove_at,$simtime(),axis_narrow_tb.scene,axis_narrow_tb.exp_ready,axis_narrow_tb.exp_valid,
                 axis_narrow_tb.s_ready,axis_narrow_tb.m_valid);
        if (axis_narrow_tb.exp_valid)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|payload|m_keep=%b,m_last=%b,m_data=%b|m_keep=%b,m_last=%b,m_data=%b",
                     drove_at,$simtime(),axis_narrow_tb.scene,axis_narrow_tb.exp_keep,axis_narrow_tb.exp_last,
                     axis_narrow_tb.exp_data,axis_narrow_tb.m_keep,axis_narrow_tb.m_last,axis_narrow_tb.m_data);
    end
endmodule
