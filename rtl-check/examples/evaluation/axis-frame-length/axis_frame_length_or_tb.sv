`timescale 1ns/1ps
module axis_frame_length_or_tb;
    logic clk = 0, rst_n = 0, s_valid = 0, s_last = 0, m_ready = 0;
    logic [3:0] s_keep = 0;
    wire s_ready, m_valid, m_overflow;
    wire [3:0] m_length;
    axis_frame_length #(.LANES(4), .COUNT_BITS(4)) dut(.*);
    always #5 clk = ~clk;

    task automatic step(input logic offer, consume, input logic [3:0] keep,
                        input logic [3:0] length_before, length_after);
        @(negedge clk);
        s_valid = offer;
        s_keep = keep;
        m_ready = consume;
        #1;
        if (s_ready !== consume || (m_valid !== 1'b1 || {m_length, m_overflow} !== {length_before, 1'b0}))
            $fatal(1, "Before edge expected ready=%b valid=1 length=%0d overflow=0 actual ready=%b valid=%b length=%0d overflow=%b",
                   consume, length_before, s_ready, m_valid, m_length, m_overflow);
        @(posedge clk);
        #1;
        if (s_ready !== consume || m_valid !== 1'b1 || {m_length, m_overflow} !== {length_after, 1'b0})
            $fatal(1, "After edge expected ready=%b valid=1 length=%0d overflow=0 actual ready=%b valid=%b length=%0d overflow=%b",
                   consume, length_after, s_ready, m_valid, m_length, m_overflow);
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        s_valid = 1;
        s_last = 1;
        @(posedge clk);
        #1;
        if (m_valid !== 1'b1 || m_length !== 4'd0 || m_overflow !== 1'b0)
            $fatal(1, "Empty frame must publish one zero-length result");

        step(1, 0, 4'b0010, 0, 0);
        step(1, 0, 4'b0010, 0, 0);
        step(1, 1, 4'b0010, 0, 1);
        step(1, 1, 4'b1001, 1, 2);
        step(0, 0, 4'b0000, 2, 2);

        @(negedge clk);
        m_ready = 1;
        @(posedge clk);
        #1;
        if (s_ready !== 1'b1 || m_valid !== 1'b0)
            $fatal(1, "Output must empty after its last result is consumed");
        $display("FRAME_LENGTH_OR_PASS");
        $finish;
    end
endmodule
