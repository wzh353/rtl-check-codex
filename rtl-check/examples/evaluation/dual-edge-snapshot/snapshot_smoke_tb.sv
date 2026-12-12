`timescale 1ns/1ps
module snapshot_smoke_tb;
    reg push_clk=0, pop_clk=1;
    reg [7:0] payload=8'h55;
    wire [7:0] pushed, popped;
    snapshot dut(push_clk, pop_clk, payload, pushed, popped);

    initial begin
        #5; {push_clk, pop_clk}=2'b10;
        #1;
        if (pushed !== 8'h55 || popped !== 8'h55) $fatal(1, "Initial two-edge capture failed");
        #4; payload=8'h11; {push_clk, pop_clk}=2'b01;
        #1;
        if (pushed !== 8'h55 || popped !== 8'h55) $fatal(1, "Inactive edges changed the outputs");
        $display("SNAPSHOT_SMOKE");
        $finish;
    end
endmodule
