`timescale 1ns/1ps
module axis_length_probe_tb #(parameter integer PROBE = 0);
    reg clk = 0, rst_n = 0, s_valid = 0, s_last = 0, m_ready = 0;
    reg [3:0] s_keep = 0;
    wire s_ready, m_valid, m_overflow;
    wire [3:0] m_length;
    always #5 clk = ~clk;

    axis_frame_length #(.LANES(4), .COUNT_BITS(4)) dut(.*);

    task automatic step(input bit valid, last, take, input [3:0] keep,
                        input bit ready, result, input [3:0] length);
        @(negedge clk);
        {rst_n,s_valid,s_last,m_ready,s_keep} = {1'b1,valid,last,take,keep};
        @(posedge clk);
        if ({s_ready,m_valid} !== {ready,result})
            $fatal(1, "probe=%0d expected ready/valid=%b%b actual=%b%b",
                   PROBE,ready,result,s_ready,m_valid);
        if (result && {m_length,m_overflow} !== {length,1'b0})
            $fatal(1, "probe=%0d expected length=%0d overflow=0 actual length=%0d overflow=%b",
                   PROBE,length,m_length,m_overflow);
    endtask

    initial begin
        @(posedge clk);
        case (PROBE)
            0: begin
                step(1,1,1,4'h3, 1,0,0);
                step(0,0,1,4'h0, 1,1,2);
            end
            1: begin
                // Exactly 15 accepted bytes. No result or input is blocked.
                step(1,0,1,4'hb, 1,0,0);
                step(1,0,1,4'hf, 1,0,0);
                step(1,0,1,4'hf, 1,0,0);
                step(1,1,1,4'hf, 1,0,0);
                step(0,0,1,4'h0, 1,1,15);
            end
            2: begin
                // A pending empty result blocks one three-byte head for one edge.
                step(1,1,0,4'h0, 1,0,0);
                step(1,0,0,4'hb, 0,1,0);
                step(1,0,1,4'hb, 1,1,0);
                step(1,1,1,4'h0, 1,0,0);
                step(0,0,1,4'h0, 1,1,3);
            end
            default: $fatal(1, "Unknown length probe %0d", PROBE);
        endcase
        step(0,0,1,4'h0, 1,0,0);
        $display("LENGTH_PROBE_PASS probe=%0d", PROBE);
        $finish;
    end
endmodule
