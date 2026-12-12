`timescale 1ns/1ps
module oddr_latency_tb;
    reg clk = 0;
    reg d0 = 0;
    reg d1 = 0;
    wire q0;
    integer frame = -1;

    GSR GSR(.GSRI(1'b1));
    ODDR uut(.CLK(clk), .TX(1'b0), .D0(d0), .D1(d1), .Q0(q0), .Q1());
    always #20 clk = ~clk;

    initial begin
        repeat (2) @(negedge clk);
        #4 d0 = 1;
        @(negedge clk);
        #4 begin d0 = 0; d1 = 1; end
        @(negedge clk);
        #4 d1 = 0;
    end

    always @(posedge clk) begin
        frame = frame + 1;
        $display("ODDR_CAPTURE|%0d|%0d|%b|%b", $time, frame, d0, d1);
        #16;
        $display("ODDR_SAMPLE|%0d|%0d|rise|%b", $time, frame, q0);
        if (q0 !== (frame == 4)) $fatal(1, "Wrong rising half for frame %0d", frame);
    end

    always @(negedge clk) begin
        #16;
        $display("ODDR_SAMPLE|%0d|%0d|fall|%b", $time, frame, q0);
        if (q0 !== (frame == 5)) $fatal(1, "Wrong falling half for frame %0d", frame);
        if (frame == 6) begin
            $display("ODDR_NATIVE_LATENCY_PASS");
            $finish;
        end
    end
endmodule
