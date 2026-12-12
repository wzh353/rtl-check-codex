`timescale 1ns/1ps
module stream_observer;
    time driven_at;
    initial $display("RTL_WAVE_SEED|none");
    always @(stream_tb.drove) begin
        driven_at = $simtime();
        $display("RTL_WAVE_DRIVE|%0d|rst_n=%b,in_valid=%b,in_data=%b,in_last=%b,out_ready=%b",
            driven_at,stream_tb.rst_n,stream_tb.in_valid,stream_tb.in_data,stream_tb.in_last,stream_tb.out_ready);
    end
    always @(stream_tb.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|head|out_data=%b,out_last=%b|out_data=%b,out_last=%b",
            driven_at,$simtime(),stream_tb.scene,stream_tb.expected[7:0],stream_tb.expected[8],stream_tb.out_data,stream_tb.out_last);
endmodule
