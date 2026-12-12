`timescale 1ns/1ps
module axis_packet_tb;
    localparam [8:0] END_OF_PACKET = 9'h100;
    reg clk=0, rst_n=0, s_valid=0, s_last=0, m_ready=0;
    reg [15:0] s_data=0;
    reg [1:0] s_keep=0;
    wire s_ready, m_valid, m_keep, m_last;
    wire [7:0] m_data;
    axis_narrow dut(.*);
    always #5 clk = ~clk;

    reg [8:0] expected [0:255];
    integer next_write=0, next_read=0, cadence=0;
    integer words=0, bytes=0, ends=0, empty_ends=0, discarded=0, stalled=0;
    bit force_stall=0, was_stalled=0;
    reg held_keep, held_last;
    reg [7:0] held_data;

    always @(negedge clk) begin
        if (!rst_n) begin
            cadence = 0;
            m_ready = 0;
        end else begin
            cadence = cadence+1;
            m_ready = !force_stall && cadence % 7 >= 3;
        end
    end

    task automatic remember(input [8:0] token);
        if (next_write >= 256) $fatal(1,"packet reference queue overflow");
        expected[next_write] = token;
        next_write = next_write+1;
    endtask

    task automatic observe(input [8:0] token);
        if (next_read >= next_write)
            $fatal(1,"unexpected packet event index=%0d actual=%03h",next_read,token);
        if (token !== expected[next_read])
            $fatal(1,"packet event index=%0d expected=%03h actual=%03h",next_read,expected[next_read],token);
        next_read = next_read+1;
    endtask

    always @(posedge clk) begin
        if (!rst_n) begin
            discarded = discarded + next_write - next_read;
            next_write = 0;
            next_read = 0;
            was_stalled = 0;
        end else begin
            if (((^{s_ready, m_valid}) === 1'bx) || (m_valid && ((^{m_keep,m_last}) === 1'bx)))
                $fatal(1,"unknown ready, valid, keep or last on active interface");

            if (s_valid && s_ready) begin
                if (s_keep[0]) remember({1'b0,s_data[7:0]});
                if (s_keep[1]) remember({1'b0,s_data[15:8]});
                if (s_last) remember(END_OF_PACKET);
                words = words+1;
            end

            if (was_stalled && ({m_valid,m_keep,m_last} !== {1'b1,held_keep,held_last} ||
                               (held_keep && m_data !== held_data)))
                $fatal(1,"stalled packet byte changed expected keep=%b last=%b data=%02h actual valid=%b keep=%b last=%b data=%02h",
                       held_keep,held_last,held_data,m_valid,m_keep,m_last,m_data);
            was_stalled = m_valid && !m_ready;
            if (was_stalled) begin
                {held_keep,held_last,held_data} = {m_keep,m_last,m_data};
                stalled = stalled+1;
            end

            if (m_valid && m_ready) begin
                if (!m_keep && !m_last) $fatal(1,"empty transfer has no packet end");
                if (m_keep) begin
                    observe({1'b0,m_data});
                    bytes = bytes+1;
                end
                if (m_last) begin
                    observe(END_OF_PACKET);
                    ends = ends+1;
                    if (!m_keep) empty_ends = empty_ends+1;
                end
            end
        end
    end

    task automatic submit(input [15:0] word, input [1:0] keep, input bit last);
        @(negedge clk);
        {s_valid,s_data,s_keep,s_last} = {1'b1,word,keep,last};
        @(posedge clk);
        while (s_ready !== 1'b1) @(posedge clk);
    endtask

    task automatic drain;
        @(negedge clk);
        s_valid = 0;
        repeat (14) @(negedge clk);
        if (next_read != next_write)
            $fatal(1,"incomplete packet stream next_index=%0d next_expected=%03h missing=%0d",
                   next_read,expected[next_read],next_write-next_read);
    endtask

    initial begin
        repeat (2) @(negedge clk);
        #1 rst_n = 1;
        submit(16'hc5a1, 2'b11, 1);
        submit(16'hzz3e, 2'b01, 1);
        submit(16'h7cxx, 2'b10, 1);
        submit(16'hxxxx, 2'b00, 1);
        submit(16'hab04, 2'b01, 1);
        submit(16'h4142, 2'b11, 0);
        submit(16'hzzzz, 2'b00, 1);
        submit(16'hdead, 2'b00, 0);

        for (integer first_mask=0; first_mask<4; first_mask=first_mask+1)
            for (integer final_mask=0; final_mask<4; final_mask=final_mask+1) begin
                submit({4'ha,first_mask[1:0],final_mask[1:0],4'h3,final_mask[1:0],first_mask[1:0]}, first_mask[1:0], 0);
                submit({4'h5,first_mask[1:0],final_mask[1:0],4'h8,final_mask[1:0],first_mask[1:0]}, final_mask[1:0], 1);
            end
        drain();

        // Reset while a kept byte and its packet end are still pending.
        #1 force_stall = 1;
        submit(16'hbaad, 2'b11, 1);
        @(negedge clk);
        s_valid = 0;
        @(negedge clk);
        #1 rst_n = 0;
        repeat (2) @(negedge clk);
        #1 begin
            rst_n = 1;
            force_stall = 0;
        end
        submit(16'h006d, 2'b01, 1);
        drain();

        if (discarded != 3 || stalled == 0 || empty_ends != 6)
            $fatal(1,"insufficient packet scenarios aborted=%0d stalled=%0d empty_ends=%0d",discarded,stalled,empty_ends);
        $display("PACKET_EVENTS inputs=%0d bytes=%0d ends=%0d empty_ends=%0d reset_tokens=%0d stalled_edges=%0d",
                 words,bytes,ends,empty_ends,discarded,stalled);
        $display("AXIS_PACKET_PASS");
        $finish;
    end

    initial #10000 $fatal(1,"packet test handshake timed out");
endmodule
