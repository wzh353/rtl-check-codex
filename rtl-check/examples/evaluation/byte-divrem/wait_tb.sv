`timescale 1ns/1ps
module wait_tb #(parameter integer MAX_WAIT = 4096);
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg [7:0] in_byte=0;
    wire in_ready, out_valid;
    wire [7:0] out_byte;
    stream_divrem dut(.*);
    always #5 clk=~clk;

    integer length, slot, age;
    integer levels=0, completed=0, cancelled=0, gaps=0, stalls=0;
    reg [16:0] rx_seen;
    reg [15:0] tx_seen;

    // The scoreboard advances from the planned transfers. A missing handshake
    // fails on that edge instead of changing the expected frame or its timing.
    task automatic sample(input reset, valid, input [7:0] payload, input ready,
                          input [1:0] handshake, input [7:0] expected);
        begin
            @(negedge clk);
            rst=reset; in_valid=valid; in_byte=payload; out_ready=ready;
            @(posedge clk);
            if ({in_ready,out_valid} !== handshake)
                $fatal(1,"HOLD_HANDSHAKE length=%0d slot=%0d age=%0d want=%b got=%b%b",
                       length,slot,age,handshake,in_ready,out_valid);
            if (handshake[0] && out_byte !== expected)
                $fatal(1,"HOLD_BYTE length=%0d slot=%0d age=%0d want=%02h got=%02h",
                       length,slot,age,expected,out_byte);
        end
    endtask

    // cut 1 and 2 cancel on the would-be transfer of the final input or
    // final output. Other frames complete, including the immediate recovery.
    task automatic frame(input [63:0] dividend, divisor, input integer hold, cut);
        reg [135:0] req;
        reg [127:0] rsp;
        begin : send
            req={divisor,dividend,8'hfe};
            if (!divisor) rsp={dividend,64'hffffffffffffffff};
            else rsp={dividend%divisor,dividend/divisor};
            for(slot=0;slot<17;slot=slot+1) begin
                for(age=0;age<hold;age=age+1) begin
                    sample(0,0,age[7:0]^8'h5a,1,2'b10,0);
                    gaps=gaps+1;
                end
                if (cut==1 && slot==16) begin
                    sample(1,1,req[slot*8+:8],1,2'b00,0);
                    cancelled=cancelled+1;
                    disable send;
                end
                sample(0,1,req[slot*8+:8],1,2'b10,0);
                if (hold==length) rx_seen[slot]=1;
            end
            // The first valid response is sampled at E+67 even under stall.
            repeat(66) sample(0,0,0,0,2'b00,0);
            for(slot=0;slot<16;slot=slot+1) begin
                for(age=0;age<hold;age=age+1) begin
                    sample(0,0,0,0,2'b01,rsp[slot*8+:8]);
                    stalls=stalls+1;
                end
                if (cut==2 && slot==15) begin
                    sample(1,1,8'hff,1,2'b00,0);
                    cancelled=cancelled+1;
                    disable send;
                end
                sample(0,0,0,1,2'b01,rsp[slot*8+:8]);
                if (hold==length) tx_seen[slot]=1;
            end
            completed=completed+1;
        end
    endtask

    initial begin
        if (MAX_WAIT!=256 && MAX_WAIT!=1024 && MAX_WAIT!=4096) $fatal(1,"Invalid MAX_WAIT");
        repeat(2) @(posedge clk);
        for(length=256;length<=MAX_WAIT;length=length*4) begin
            rx_seen=0; tx_seen=0; gaps=0; stalls=0;
            // Two distinct result patterns exercise quotient and remainder bytes.
            frame(64'hfedcba9876543211,3,length,0);
            frame(64'h0123456789abcdef,0,length,0);
            frame(64'h5555555555555555,7,length,1);
            frame(17,5,0,0);
            frame(64'hdeadbeefcafef00d,0,length,2);
            frame(91,9,0,0);
            levels=levels+1;
            if (!(&rx_seen) || !(&tx_seen) || gaps!=68*length || stalls!=48*length ||
                cancelled!=2*levels || completed!=4*levels) $fatal(1,"HOLD_COVERAGE");
            $display("HOLD_STATS length=%0d gaps=%0d stalls=%0d rx=%h tx=%h",
                     length,gaps,stalls,rx_seen,tx_seen);
        end
        sample(0,0,0,1,2'b10,0);
        $display("HOLD_PASS max=%0d completed=%0d cancelled=%0d",MAX_WAIT,completed,cancelled);
        $finish;
    end
endmodule
