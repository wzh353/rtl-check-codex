`timescale 1ns/1ps
module split_tb;
    reg clk=0, arst_n=1;
    reg [1:0] data=0, expected=0;
    wire [1:0] capture;
    wire release_a, release_b;
    integer edges=0, checks=0, hist, step;
    split dut (.*);
    task automatic check;
        if ({release_a,release_b,capture} !== {(edges>=2),(edges>=2),expected})
            $fatal(1,"history=%0d step=%0d edges=%0d",hist,step,edges);
        checks=checks+1;
    endtask
    task automatic assert_low;
        arst_n=0; edges=0; expected=0; #1; check;
    endtask
    task automatic release_high;
        arst_n=1; #1; check;
    endtask
    task automatic edge_step;
        #1; clk=1;
        if (edges>=2) expected=data;
        if (arst_n) edges=edges+1;
        #1; check; clk=0; #1; check;
    endtask
    initial begin
        for(hist=0;hist<4096;hist=hist+1) begin
            release_high_unchecked();
            assert_low;
            for(step=0;step<6;step=step+1) begin
                data=step+hist;
                case ((hist>>(2*step))&3)
                  0: assert_low;
                  1: release_high;
                  2: edge_step;
                  3: begin release_high; assert_low; release_high; end
                endcase
            end
        end
        $display("PASS histories=%0d checks=%0d",hist,checks);
        $finish;
    end
    task automatic release_high_unchecked;
        arst_n=1; #1;
    endtask
endmodule
