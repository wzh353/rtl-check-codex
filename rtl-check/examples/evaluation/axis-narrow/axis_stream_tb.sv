`timescale 1ns/1ps

module axis_stream_tb;
    reg clk=0, rst_n=0, s_valid=0, s_last=0, m_ready=0;
    reg [15:0] s_data=0;
    reg [1:0] s_keep=0;
    wire s_ready, m_valid, m_keep, m_last;
    wire [7:0] m_data;

    axis_narrow dut (.*);
    always #5 clk = ~clk;

    string scene;
    reg [1:0] expected_control, expected_flags;
    reg [7:0] expected_data;
    event drove, checked;

    // Control is {s_ready,m_valid}; flags are {m_keep,m_last}.
    task automatic cycle(input string label, input bit running, offer, input [15:0] word,
                         input [1:0] keep, input bit last, take,
                         input [1:0] control, flags, input [7:0] data);
        @(negedge clk);
        {rst_n,s_valid,s_data,s_keep,s_last,m_ready} = {running,offer,word,keep,last,take};
        -> drove;
        @(posedge clk);
        scene = label;
        {expected_control,expected_flags,expected_data} = {control,flags,data};
        if ({s_ready,m_valid} !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,{s_ready,m_valid});
        if (expected_control[0] && ({m_keep,m_last} !== expected_flags || (expected_flags[1] && m_data !== expected_data)))
            $fatal(1,"%s expected flags=%b data=%h actual flags=%b data=%h",
                   scene,expected_flags,expected_data,{m_keep,m_last},m_data);
        -> checked;
    endtask

    initial begin
        cycle("initial reset",          0,0,16'h0000,2'b00,0,0,2'b10,2'b00,8'h00);
        cycle("accept two-byte frame",  1,1,16'hc5a1,2'b11,1,1,2'b10,2'b00,8'h00);
        cycle("stall first byte",       1,0,16'h0000,2'b00,0,0,2'b01,2'b10,8'ha1);
        cycle("hold first byte",        1,0,16'h0000,2'b00,0,0,2'b01,2'b10,8'ha1);
        cycle("take first byte",        1,0,16'h0000,2'b00,0,1,2'b01,2'b10,8'ha1);
        cycle("take full-width tail",   1,0,16'h0000,2'b00,0,1,2'b01,2'b11,8'hc5);
        cycle("accept low-lane tail",   1,1,16'hzz3e,2'b01,1,1,2'b10,2'b00,8'h00);
        cycle("take low-lane tail",     1,0,16'h0000,2'b00,0,1,2'b01,2'b11,8'h3e);
        cycle("accept high-lane byte",  1,1,16'h7cxx,2'b10,0,1,2'b10,2'b00,8'h00);
        cycle("take high-lane byte",    1,0,16'h0000,2'b00,0,1,2'b01,2'b10,8'h7c);
        cycle("accept empty frame end", 1,1,16'hxxxx,2'b00,1,0,2'b10,2'b00,8'h00);
        cycle("stall empty frame end",  1,0,16'h0000,2'b00,0,0,2'b01,2'b01,8'h00);
        cycle("take empty frame end",   1,0,16'h0000,2'b00,0,1,2'b01,2'b01,8'h00);
        cycle("accept kept Z payload",  1,1,16'hffbz,2'b01,1,1,2'b10,2'b00,8'h00);
        cycle("take kept Z payload",    1,0,16'h0000,2'b00,0,1,2'b01,2'b11,8'hbz);
        cycle("accept empty no-op",     1,1,16'hdead,2'b00,0,1,2'b10,2'b00,8'h00);
        cycle("idle after empty no-op", 1,0,16'h0000,2'b00,0,1,2'b10,2'b00,8'h00);
        cycle("accept frame to reset",  1,1,16'hbaad,2'b11,1,0,2'b10,2'b00,8'h00);
        cycle("stall before reset",     1,0,16'h0000,2'b00,0,0,2'b01,2'b10,8'had);
        cycle("reset cancels frame",    0,0,16'h0000,2'b00,0,0,2'b01,2'b10,8'had);
        cycle("hold reset",             0,0,16'h0000,2'b00,0,0,2'b10,2'b00,8'h00);
        cycle("accept kept X payload",  1,1,16'h00xd,2'b01,1,1,2'b10,2'b00,8'h00);
        cycle("take kept X payload",    1,0,16'h0000,2'b00,0,1,2'b01,2'b11,8'hxd);
        cycle("drained",                1,0,16'h0000,2'b00,0,1,2'b10,2'b00,8'h00);
        // Let the observer consume the final checked event before ending simulation.
        @(negedge clk);
        $display("AXIS_STREAM_PASS");
        $finish;
    end
endmodule
