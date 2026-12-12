module cic_formal(input wire clk,rst,in_valid,out_ready,input wire signed [3:0] in_sample,
                  output wire in_ready,out_valid,output wire signed [5:0] out_sample);
    cic_stream #(.WIDTH(4),.RATE(2),.DELAY(1),.STAGES(2)) dut(.*);
    reg seen=0, phase, pending, was_stalled, was_idle;
    reg signed [5:0] answer, previous_output;
    reg signed [3:0] previous_input, older_input;
    wire signed [5:0] now_ext=in_sample, prev_ext=previous_input, older_ext=older_input;
    wire signed [5:0] fir=now_ext+prev_ext+prev_ext+older_ext;
    always @(posedge clk) begin
        seen<=1;
        was_stalled<=!rst && out_valid && !out_ready;
        previous_output<=out_sample;
        was_idle<=!rst && !in_valid;
        if (rst) begin
            phase<=0; pending<=0; answer<=0; previous_input<=0; older_input<=0;
        end else begin
            if (out_ready) pending<=0;
            if (in_valid && (!pending || out_ready)) begin
                phase<=!phase; older_input<=previous_input; previous_input<=in_sample;
                if (phase) begin pending<=1; answer<=fir; end
            end
        end
    end
    always @* begin
        if (!seen) assume (rst);
        if (seen) begin
            input_space: assert (in_ready==(!pending || out_ready));
            output_due: assert (out_valid==pending);
            if (pending) signed_fir: assert (out_sample==answer);
            if (!rst && was_stalled) held_word: assert (out_valid && out_sample==previous_output);
            if (!rst && was_stalled) retire_negative: cover (out_ready && out_valid && out_sample[5]);
            if (!rst && was_idle) finish_group_after_gap: cover (phase && in_ready && in_valid);
        end
    end
endmodule
