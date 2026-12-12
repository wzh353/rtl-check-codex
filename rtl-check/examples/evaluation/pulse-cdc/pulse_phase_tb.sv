`timescale 1ns/1ps
module pulse_phase_tb;
    reg src_clk=0,dst_clk=0,rst_n=1,src_pulse=0;
    wire dst_pulse;
    pulse_sync dut(.*);
    integer a,b,history,delivered=0, accepted=0;
    task automatic src(input bit pulse);
        src_pulse=pulse; #1; src_clk=1; #1; src_clk=0; src_pulse=0; #1;
        if(pulse) accepted=accepted+1;
    endtask
    task automatic dst(input bit want);
        #1; dst_clk=1; #1;
        if(dst_pulse!==want) $fatal(1,"history=%0d accepted=%0d expected=%b got=%b",history,accepted,want,dst_pulse);
        if(dst_pulse) delivered=delivered+1;
        dst_clk=0; #1;
    endtask
    task automatic spaced(input integer phase);
        repeat(phase) begin src(0); dst(0); end
        src(1); dst(0); src(0); dst(1); dst(0);
    endtask
    initial begin
        history=0;
        for(a=0;a<4;a=a+1) for(b=0;b<4;b=b+1) begin
            rst_n=1; #1; rst_n=0; #1; rst_n=1;
            spaced(a); spaced(b);
            history=history+1;
        end
        if(history!=16||delivered!=32||accepted!=32) $fatal(1,"valid campaigns incomplete");
        $display("LEGAL_PHASE_HISTORIES %0d DELIVERED %0d",history,delivered);
        rst_n=0; #1; rst_n=1;
        src(1); src(0); src(1); dst(0); dst(0); dst(0);
        if(accepted!=34||delivered!=32) $fatal(1,"unexpected result in unspaced experiment");
        $display("OUTSIDE_SPACING ISSUED 2 DELIVERED 0");
        $display("PHASE_VALIDATED"); $finish;
    end
endmodule
