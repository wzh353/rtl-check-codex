`timescale 1ns/1ps
module debounce_history_tb;
    reg clk=0, rst_n=0, enable=1, sample=0;
    wire level;
    debounce3 dut(.*);
    always #5 clk = ~clk;
    reg initialized=0, expected=0;
    integer opposites=0, checked=0, history, step;

    task automatic check_level;
        reg want;
        begin
            want = enable ? expected : sample;
            if (level !== want)
                $fatal(1,"history=%0h step=%0d rst_n=%b enable=%b sample=%b expected=%b actual=%b time=%0t",
                       history,step,rst_n,enable,sample,want,level,$time);
        end
    endtask

    task automatic reset_filter;
        begin
            @(negedge clk); rst_n=0; enable=1; sample=0;
            #1; if (initialized) check_level();
            @(posedge clk); #1;
            expected=0; opposites=0; initialized=1; check_level();
        end
    endtask

    task automatic drive(input reg raw_value, input reg filter_enable);
        begin
            @(negedge clk); rst_n=1; sample=raw_value; enable=filter_enable;
            #1; check_level();
            @(posedge clk); #1;
            if (sample == expected) opposites=0;
            else begin
                opposites=opposites+1;
                if (opposites == 3) begin expected=sample; opposites=0; end
            end
            check_level();
            checked=checked+1;
        end
    endtask

    initial begin
        // All six-edge histories of the {enable,sample} pair include both
        // three-sample transitions and every bypass placement during them.
        for (history=0; history<4096; history=history+1) begin
            reset_filter();
            for (step=0; step<6; step=step+1)
                drive(history[2*step],history[2*step+1]);
        end
        if (checked != 24576) $fatal(1,"Incomplete history campaign");
        $display("DEBOUNCE_HISTORIES histories=%0d sampled_edges=%0d",history,checked);
        // Discard a partially qualified press on reset, then start afresh.
        reset_filter(); drive(1,1); drive(1,1); reset_filter(); drive(1,1);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
