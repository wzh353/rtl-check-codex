`timescale 1ps/1ps
module edges_phase_tb;
    reg clk=0, valid=1;
    reg [1:0] rising_data=2'b10, falling_data=0;
    wire [1:0] tx;
    integer phase=-1803;

    ddr_tx dut(.*);
    always #20000 clk=~clk;

    initial begin
        if ($value$plusargs("PHASE_PS=%d", phase)) begin end
        if (phase < -10000 || phase > 10000) $fatal(1, "Invalid DDR input phase");

        repeat (3) @(negedge clk);
        #(20000+phase);
        rising_data[0]=1;
        #7000;
        rising_data[0]=0;

        repeat (2) @(negedge clk);
        @(posedge clk);
        #16000;
        if (tx[1] !== 1'b1) $fatal(1, "Other DDR lane rising bit expected=1 actual=%b", tx[1]);
        @(negedge clk);
        #16000;
        if (tx[1] !== 1'b0) $fatal(1, "Other DDR lane falling bit expected=0 actual=%b", tx[1]);
        $display("GOWIN_PHASE_PASS");
        $finish;
    end
endmodule
