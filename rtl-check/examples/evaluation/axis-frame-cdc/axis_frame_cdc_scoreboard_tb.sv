`timescale 1ns/1ps
module axis_frame_cdc_scoreboard_tb #(
    parameter integer ADDR_WIDTH = 2,
    parameter integer DATA_WIDTH = 8,
    parameter integer S_HALF_NS = 7,
    parameter integer M_HALF_NS = 3
);
    localparam integer DEPTH = 1 << ADDR_WIDTH;
    reg s_clk=0, m_clk=0, s_rst_n=1, m_rst_n=1;
    reg s_valid=0, s_last=0, s_bad=0, m_ready=0, allow_reads=1;
    reg [DATA_WIDTH-1:0] s_data=0;
    wire s_ready, m_valid, m_last;
    wire [DATA_WIDTH-1:0] m_data;
    axis_frame_cdc #(.DATA_WIDTH(DATA_WIDTH), .ADDR_WIDTH(ADDR_WIDTH)) dut(.*);
    always #S_HALF_NS s_clk = !s_clk;
    always #M_HALF_NS m_clk = !m_clk;

    reg [DATA_WIDTH-1:0] expected_data [0:511];
    reg expected_last [0:511];
    integer queued=0, received=0, good_frames=0, out_frames=0;
    integer offered_frames=0, source_stalls=0, sink_stalls=0, simultaneous=0;
    integer ready_cycle=0;
    reg stalled=0, stalled_last;
    reg [DATA_WIDTH-1:0] stalled_data;

    function automatic [DATA_WIDTH-1:0] word_at(input integer id, index);
        word_at = DATA_WIDTH'(id*39 + index*271 + 341);
        if (id == 5 && index == 0) begin
            word_at[0] = 1'bz;
            word_at[1] = 1'bx;
        end
    endfunction

    task automatic send(input integer length, id, input bit bad, hold_first);
        for (integer i=0; i<length; i=i+1) begin
            integer waited;
            @(negedge s_clk);
            s_valid=1; s_data=word_at(id,i); s_last=(i==length-1); s_bad=s_last && bad;
            @(posedge s_clk);
            waited=0;
            while (s_ready !== 1'b1) begin
                if (waited == 120)
                    $fatal(1,"Timed out offering frame=%0d word=%0d after earlier words were accepted",id,i);
                waited=waited+1;
                @(posedge s_clk);
            end
            if (hold_first && i==0) begin
                @(negedge s_clk); s_valid=0;
                repeat (7) @(negedge m_clk);
            end
        end
        // When the clocks coincide, update the reference queue after the sink sampled that edge.
        #0.001;
        offered_frames=offered_frames+1;
        if (!bad && length<=DEPTH) begin
            for (integer j=0; j<length; j=j+1) begin
                expected_data[queued]=word_at(id,j);
                expected_last[queued]=(j==length-1);
                queued=queued+1;
            end
            good_frames=good_frames+1;
        end
        @(negedge s_clk); s_valid=0;
    endtask

    always @(negedge m_clk) begin
        ready_cycle=ready_cycle+1;
        m_ready=m_rst_n && allow_reads && ready_cycle%7!=2 && ready_cycle%7!=3;
    end

    always @(posedge s_clk)
        if (s_rst_n && s_valid && s_ready===1'b0) source_stalls=source_stalls+1;

    always @(posedge m_clk) begin
        if (!m_rst_n) stalled=0;
        else begin
            if (($time-S_HALF_NS) % (2*S_HALF_NS) == 0) simultaneous=simultaneous+1;
            if (stalled && {m_valid,m_last,m_data} !== {1'b1,stalled_last,stalled_data})
                $fatal(1,"Output changed while stalled at word=%0d",received);
            if (m_valid !== 1'b0 && m_valid !== 1'b1)
                $fatal(1,"Output valid is unknown");
            if (m_valid) begin
                if (received>=queued) $fatal(1,"Published an uncommitted or discarded frame");
                if ({m_last,m_data} !== {expected_last[received],expected_data[received]})
                    $fatal(1,"Word %0d expected last=%b data=%b got last=%b data=%b",
                           received,expected_last[received],expected_data[received],m_last,m_data);
                if (m_ready) begin
                    received=received+1;
                    if (m_last) out_frames=out_frames+1;
                end else sink_stalls=sink_stalls+1;
            end
            stalled=m_valid && !m_ready;
            stalled_last=m_last;
            stalled_data=m_data;
        end
    end

    task automatic drain;
        for (integer step=0; step<400 && received<queued; step=step+1) @(negedge m_clk);
        if (received!=queued) $fatal(1,"Drain timed out: expected %0d words got %0d",queued,received);
    endtask

    initial begin
        #1; s_rst_n=0; m_rst_n=0;
        repeat (3) @(negedge s_clk);
        #1; s_rst_n=1;
        repeat (3) @(negedge m_clk);
        #1; m_rst_n=1;
        send(2,5,0,1);
        drain();

        allow_reads=0;
        send(DEPTH,10,0,0);
        fork
            send(1,11,0,0);
            begin
                repeat (11) @(negedge m_clk);
                #0.001; allow_reads=1;
            end
        join
        drain();

        send(DEPTH+2,12,0,0);
        send(1,13,0,0);
        send(DEPTH,14,1,0);
        for (integer frame=0; frame<26; frame=frame+1)
            send(1+frame%(DEPTH+3),20+frame,(frame%6==1),0);
        drain();
        repeat (9) @(negedge m_clk);
        if (out_frames!=good_frames || offered_frames!=32 || good_frames<12 ||
            source_stalls<3 || sink_stalls<3 || simultaneous<3)
            $fatal(1,"Insufficient frame history, coincidence or backpressure coverage");
        $display("AXIS_FRAME_CDC_SCOREBOARD_PASS width=%0d depth=%0d frames=%0d dropped=%0d words=%0d source_stalls=%0d sink_stalls=%0d coincident=%0d",
                 DATA_WIDTH,DEPTH,out_frames,offered_frames-out_frames,received,source_stalls,sink_stalls,simultaneous);
        $finish;
    end

    initial begin
        #60000; $fatal(1,"Scoreboard exceeded the simulation bound");
    end
endmodule
