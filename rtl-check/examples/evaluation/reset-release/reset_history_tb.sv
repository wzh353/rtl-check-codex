`timescale 1ns/1ps
module reset_history_tb;
    reg clk=0, arst_n=1;
    wire released;
    integer history, step, release_edges, visited=0;
    reset_release dut (.*);
    task automatic check;
        if (released !== (release_edges>=2))
            $fatal(1,"history=%0d step=%0d edges=%0d reset_n=%b released=%b",history,step,release_edges,arst_n,released);
    endtask
    task automatic assert_low;
        arst_n=0; release_edges=0; #1; check;
    endtask
    task automatic let_go;
        arst_n=1; #1; check;
    endtask
    task automatic pulse_clock;
        #1; clk=1;
        if (arst_n && release_edges<2) release_edges=release_edges+1;
        if (!arst_n) release_edges=0;
        #1; check; clk=0; #1;
    endtask
    initial begin
        for(history=0;history<64;history=history+1) begin
            arst_n=1; #1; assert_low;
            for(step=0;step<3;step=step+1)
                case ((history>>(2*step))&3)
                    0: assert_low;
                    1: let_go;
                    2: pulse_clock;
                    3: begin let_go; assert_low; let_go; end
                endcase
            visited=visited+1;
        end
        $display("CHECKED_RESET_HISTORIES %0d",visited);
        $display("RESET_HISTORIES_PASS"); $finish;
    end
endmodule
