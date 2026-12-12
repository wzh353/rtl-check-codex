`ifdef __ICARUS__
`timescale 1ps/1ps
`else
`timescale 1fs/1fs
`endif
module queue_boundary_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(queue_boundary_tb.driven) begin
        drive_tick = $time;
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,in_valid=%b,in_data=%b,in_last=%b,out_ready=%b",
                 drive_tick, queue_boundary_tb.rst_n, queue_boundary_tb.in_valid,
                 queue_boundary_tb.in_data, queue_boundary_tb.in_last, queue_boundary_tb.out_ready);
    end
    always @(queue_boundary_tb.checked) begin
        if (!queue_boundary_tb.rst_n)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|out_valid=%b|out_valid=%b",
                     drive_tick, $time, queue_boundary_tb.scene,
                     queue_boundary_tb.pending, queue_boundary_tb.out_valid);
        else
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control|in_ready=%b,out_valid=%b|in_ready=%b,out_valid=%b",
                     drive_tick, $time, queue_boundary_tb.scene, queue_boundary_tb.space,
                     queue_boundary_tb.pending, queue_boundary_tb.in_ready, queue_boundary_tb.out_valid);
        if (queue_boundary_tb.pending)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|sample|out_data=%b,out_last=%b|out_data=%b,out_last=%b",
                     drive_tick, $time, queue_boundary_tb.scene,
                     queue_boundary_tb.expected[7:0], queue_boundary_tb.expected[8],
                     queue_boundary_tb.out_data, queue_boundary_tb.out_last);
    end
endmodule
