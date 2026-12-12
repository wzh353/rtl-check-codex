`timescale 1ns/1ps
module stream_tb;
    reg clk=0, rst_n=0, in_valid=0, in_last=0, out_ready=0;
    reg [7:0] in_data=0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    skid_stage dut(.*);
    always #5 clk = ~clk;

    integer cycle, sent=0, received=0;
    bit pressure, monitor_stalls, previously_stalled=0;
    reg [8:0] expected, stalled_word;
    string scene;
    event drove, checked;

    function automatic [8:0] word_at(input integer index);
        case (index)
            0: word_at=9'h131;
            1: word_at=9'h0c2;
            2: word_at=9'h15a;
            3: word_at=9'h19d;
            default: word_at=9'h000;
        endcase
    endfunction

    task automatic drive(input bit offer, input [8:0] word, input bit ready);
        {in_valid, in_last, in_data, out_ready} = {offer, word, ready};
        -> drove;
    endtask

    initial begin
        pressure = $test$plusargs("PRESSURE");
        monitor_stalls = $test$plusargs("MONITOR_STALLS");
        for (cycle=0; cycle<9; cycle=cycle+1) begin
            @(negedge clk);
            rst_n = 1;
            // A blocked input remains offered until the stage accepts it.
            drive(sent<4, word_at(sent), !(pressure && (cycle==1 || cycle==2)));
            @(posedge clk);
            if (monitor_stalls && previously_stalled && {out_valid, out_last, out_data} !== {1'b1, stalled_word})
                $fatal(1,"stalled output changed before acceptance");
            if (out_valid && (out_ready || monitor_stalls)) begin
                if (received>=sent) $fatal(1,"extra beat=%0d actual=%03h accepted_inputs=%0d",received,{out_last,out_data},sent);
                expected = word_at(received);
                case (cycle)
                    1: scene = pressure ? "capture spill" : "first transfer";
                    2: scene = pressure ? "full stall" : "second transfer";
                    3: scene = pressure ? "release head" : "third transfer";
                    4: scene = pressure ? "retire spill" : "fourth transfer";
                    default: scene = "stream transfer";
                endcase
                -> checked;
                if ({out_last, out_data} !== expected)
                    $fatal(1,"beat=%0d ready=%b expected=%03h actual=%03h",received,out_ready,expected,{out_last,out_data});
            end
            previously_stalled = out_valid && !out_ready;
            if (previously_stalled) stalled_word = {out_last, out_data};
            if (out_valid && out_ready) received = received+1;
            if (in_valid && in_ready) sent = sent+1;
        end
        if (sent != 4 || received != 4) $fatal(1,"incomplete stream sent=%0d received=%0d",sent,received);
        $display("STREAM beats=%0d pressure=%0d monitor_stalls=%0d",received,pressure,monitor_stalls);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
