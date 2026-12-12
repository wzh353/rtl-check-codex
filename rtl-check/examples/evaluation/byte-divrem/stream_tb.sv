`timescale 1ns/1ps
module stream_tb;
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg [7:0] in_byte=0;
    wire in_ready, out_valid;
    wire [7:0] out_byte;
    stream_divrem dut(.*);
    always #5 clk=!clk;
    integer edges=0, sent=0, received=0, blocked=0, complete=0;
    string scene;

    task automatic step(input bit reset, offer, take, input [7:0] value,
                        input [1:0] control, input [7:0] expected);
        @(negedge clk);
        rst=reset; in_valid=offer; out_ready=take; in_byte=value;
        @(posedge clk);
        edges=edges+1;
        if ({in_ready,out_valid} !== control)
            $fatal(1,"%0s edge=%0d handshake expected=%b got=%b",scene,edges,control,{in_ready,out_valid});
        if (out_valid && out_byte !== expected)
            $fatal(1,"%0s edge=%0d byte expected=%h got=%h",scene,edges,expected,out_byte);
        if (in_valid && in_ready) sent=sent+1;
        if (out_valid && out_ready) received=received+1;
        if (out_valid && !out_ready) blocked=blocked+1;
    endtask

    task automatic request(input [7:0] mode, input [63:0] a,b, input integer count);
        reg [135:0] bytes;
        integer n;
        bytes={b,a,mode};
        for (n=0;n<count;n=n+1) begin
            if (n==4 || n==16) step(0,0,1,8'ha5,2'b10,0);
            step(0,1,1,bytes[8*n+:8],2'b10,0);
        end
    endtask

    task automatic response(input [63:0] q,r, input bit offer_next, cancel);
        integer n;
        reg [127:0] bytes;
        bytes={r,q};
        repeat(66) step(0,offer_next,0,0,2'b00,0);
        for(n=0;n<16;n=n+1) begin
            if (n==0 || n==7 || n==15) repeat(3) step(0,offer_next,0,0,2'b01,bytes[8*n+:8]);
            if (n==15 && cancel) step(1,1,1,0,2'b00,0);
            else step(0,offer_next,1,0,2'b01,bytes[8*n+:8]);
        end
        if(!cancel) complete=complete+1;
    endtask

    initial begin
        scene="Reset"; step(1,1,1,0,2'b00,0);
        scene="Precision";
        request(1,64'd9007199254740995,-64'd2,17);
        response(64'hffefffffffffffff,1,1,0);
        scene="Large remainder";
        request(0,64'hfedcba9876543210,64'h0102030405060708,17);
        response(252,64'h00e1c2a384654630,0,0);
        scene="Partial reset";
        request(0,123,456,9); step(1,1,1,0,2'b00,0);
        scene="Zero divisor";
        request(1,64'hf0e1d2c3b4a59687,0,17);
        response(-1,64'hf0e1d2c3b4a59687,0,0);
        scene="Busy reset";
        request(0,7,2,17); repeat(30) step(0,0,1,0,2'b00,0);
        step(1,0,1,0,2'b00,0);
        scene="Overflow";
        request(1,64'h8000000000000000,-1,17);
        response(64'h8000000000000000,0,0,0);
        scene="Stalled reset";
        request(1,-7,3,17); response(-2,-1,0,1);
        scene="Recovery";
        request(0,64'h1122334455667788,64'h103,17);
        response(64'h0010ef651516240b,64'h67,0,0);
        repeat (3) step(0,0,1,0,2'b10,0);
        if (sent!=128 || received!=95 || blocked!=54 || complete!=5)
            $fatal(1,"Coverage sent=%0d received=%0d held=%0d complete=%0d",sent,received,blocked,complete);
        $display("STREAM_STATS edges=%0d sent=%0d received=%0d blocked=%0d complete=%0d cancelled=3",edges,sent,received,blocked,complete);
        $display("STREAM_PASS");
        $finish;
    end
endmodule
