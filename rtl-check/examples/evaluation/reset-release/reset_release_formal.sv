module reset_release_formal(input clk, arst_n, output released, output reg [2:0] phase=0);
    reset_release dut(.*);

    always @(posedge clk) begin
        if (phase==0 || phase==4) reset_active: assume(!arst_n);
        else if (phase<4) reset_inactive: assume(arst_n);

        if (phase==1 || phase==2) before_two_edges: assert(!released);
        if (phase==3) after_two_edges: assert(released);
        if (phase==4) clear_before_edge: assert(!released);

        release_after_two: cover(phase==3 && released);
        reset_asserted: cover(phase==4 && !arst_n);

        if (phase<5) phase<=phase+1'b1;
    end
endmodule
