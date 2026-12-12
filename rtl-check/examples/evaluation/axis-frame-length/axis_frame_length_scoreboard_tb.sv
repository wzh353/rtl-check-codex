`timescale 1ns/1ps
module axis_frame_length_scoreboard_tb #(
    parameter integer LANES = 4,
    parameter integer COUNT_BITS = 4
);
    localparam integer LIMIT = (1 << COUNT_BITS)-1;
    reg clk=0, rst_n=0, s_valid=0, s_last=0, m_ready=0;
    reg [LANES-1:0] s_keep=0;
    wire s_ready, m_valid, m_overflow;
    wire [COUNT_BITS-1:0] m_length;
    axis_frame_length #(.LANES(LANES),.COUNT_BITS(COUNT_BITS)) dut(.*);
    always #5 clk = !clk;

    integer frame_bytes=0, live_result=0, accepted_beats=0, completed=0, valid_bytes=0;
    integer empty_count=0, exact_count=0, overflow_count=0, blocked=0, replaced=0, discarded=0;
    bit result_pending=0;

    task automatic tick(input bit active, offer, tail, take, input [LANES-1:0] keep);
        bit ready, overflow, consume;
        integer length_before, bytes_this_beat;
        @(negedge clk);
        {rst_n,s_valid,s_last,m_ready,s_keep}={active,offer,tail,take,keep};
        @(posedge clk);
        ready=active && (!result_pending || take);
        if (s_ready !== ready || m_valid !== result_pending)
            $fatal(1,"Wrong handshake for beat %0d expected ready=%b valid=%b got ready=%b valid=%b",
                   accepted_beats,ready,result_pending,s_ready,m_valid);
        if (result_pending) begin
            overflow=(live_result>LIMIT);
            length_before=overflow ? LIMIT : live_result;
            if ({m_length,m_overflow} !== {COUNT_BITS'(length_before),overflow})
                $fatal(1,"Result %0d expected count=%0d overflow=%b got count=%0d overflow=%b",
                       completed,length_before,overflow,m_length,m_overflow);
        end

        if (!active) begin
            if (result_pending || frame_bytes != 0) discarded=discarded+1;
            result_pending=0;
            frame_bytes=0;
        end else begin
            consume=result_pending && take;
            if (consume) begin
                completed=completed+1;
                valid_bytes=valid_bytes+live_result;
                if (live_result==0) empty_count=empty_count+1;
                if (live_result==LIMIT) exact_count=exact_count+1;
                if (live_result>LIMIT) overflow_count=overflow_count+1;
                result_pending=0;
            end
            if (offer && !ready) blocked=blocked+1;
            if (offer && ready) begin
                accepted_beats=accepted_beats+1;
                bytes_this_beat=0;
                for (integer bit_number=0; bit_number<LANES; bit_number=bit_number+1)
                    if ((keep & (LANES'(1) << bit_number)) != 0) bytes_this_beat=bytes_this_beat+1;
                frame_bytes=frame_bytes+bytes_this_beat;
                if (tail) begin
                    if (consume) replaced=replaced+1;
                    live_result=frame_bytes;
                    result_pending=1;
                    frame_bytes=0;
                end
            end
        end
    endtask

    task automatic send(input [LANES-1:0] keep, input bit tail, input integer stalls);
        if (result_pending)
            repeat (stalls) tick(1,1,tail,0,keep);
        tick(1,1,tail,1,keep);
    endtask

    initial begin
        tick(0,0,0,0,0);
        for (integer mask=0; mask<(1<<LANES); mask=mask+1)
            send(LANES'(mask),1,mask%3);

        for (integer frame=0; frame<24; frame=frame+1)
            for (integer beat=0; beat<=frame%9; beat=beat+1)
                send(LANES'(frame*13 + beat*7),beat==frame%9,frame%4);
        tick(1,0,0,1,0);

        for (integer remaining=LIMIT; remaining>0; remaining=remaining-LANES) begin
            integer lanes_this_beat;
            lanes_this_beat=(remaining>LANES) ? LANES : remaining;
            send(LANES'((1<<lanes_this_beat)-1),remaining<=LANES,1);
        end
        tick(1,0,0,1,0);

        send('1,0,0);
        tick(0,0,0,0,0);
        send(0,1,0);
        tick(1,0,0,1,0);
        send('1,1,0);
        tick(0,0,0,0,0);
        tick(1,0,0,1,0);
        #1;
        if (!empty_count || !exact_count || !overflow_count || !blocked || !replaced || discarded!=2)
            $fatal(1,"Insufficient frame, backpressure, replacement or reset coverage");
        $display("FRAME_LENGTH_SCOREBOARD_PASS lanes=%0d count_bits=%0d beats=%0d results=%0d bytes=%0d empty=%0d exact=%0d overflow=%0d blocked=%0d replaced=%0d resets=%0d",
                 LANES,COUNT_BITS,accepted_beats,completed,valid_bytes,empty_count,exact_count,overflow_count,blocked,replaced,discarded);
        $finish;
    end
endmodule
