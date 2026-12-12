`timescale 1ns/1ps
module elastic_guard_replay_tb;
    reg clk = 0, rst_n, in_valid, in_last, out_ready;
    reg [7:0] in_data;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    reg [35:0] drives;
    reg queued = 0;
    reg [8:0] queued_word;
    integer step;
    elastic_stage dut (.*);

    initial begin
        if (!$value$plusargs("DRIVES=%b", drives))
            drives = {12'h000, 12'hfff, 12'h800};
        if (drives[35] !== 1'b0 || (^drives === 1'bx))
            $fatal(1, "DRIVES must start with synchronous reset and contain binary values");
        for (step = 1; step <= 3; step = step + 1) begin
            {rst_n, in_valid, in_data, in_last, out_ready} = drives[12*(3-step) +: 12];
            #1;
            $display("GUARD_REPLAY step=%0d rst_n=%b in_valid=%b in_data=%08b in_last=%b out_ready=%b in_ready=%b out_valid=%b out_data=%08b out_last=%b",
                step, rst_n, in_valid, in_data, in_last, out_ready, in_ready, out_valid, out_data, out_last);
            if (step > 1) begin
                if (in_ready !== (!queued || out_ready) || out_valid !== queued)
                    $fatal(1, "guarded step %0d handshake mismatch", step);
                if (queued && {out_last, out_data} !== queued_word)
                    $fatal(1, "guarded step %0d payload expected=%03h actual=%03h out_ready=%b",
                        step, queued_word, {out_last, out_data}, out_ready);
            end
            #4 clk = 1;
            if (!rst_n)
                queued = 0;
            else if (!queued || out_ready) begin
                queued = in_valid;
                if (in_valid)
                    queued_word = {in_last, in_data};
            end
            #5 clk = 0;
        end
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
