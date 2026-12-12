`timescale 1ns/1ps
module packet_tb;
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg [7:0] in_byte=0;
    wire in_ready, out_valid;
    wire [7:0] out_byte;
    stream_divrem dut(.*);
    always #3 clk=!clk;

    localparam [63:0] SEED=64'ha530c47e8d2f196b;
    reg [63:0] random_state=SEED;
    integer ticks=0, complete=0, cancels=0, stalls=0, holes=0;
    task automatic advance;
        random_state=random_state^(random_state<<13);
        random_state=random_state^(random_state>>7);
        random_state=random_state^(random_state<<17);
    endtask

    // Check the assembled response using a wide identity, not 64-bit wrapping.
    task automatic check_pair(input bit mode, input [63:0] a,b,q,r);
        reg signed [129:0] x,y,u,v;
        x={{66{mode && a[63]}},a}; y={{66{mode && b[63]}},b};
        u={{66{mode && q[63]}},q}; v={{66{mode && r[63]}},r};
        if (b==0) begin
            if (q!==64'hffffffffffffffff || r!==a) $fatal(1,"PACKET_ZERO");
        end else if (mode && a==64'h8000000000000000 && b==64'hffffffffffffffff) begin
            if (q!==a || r!=0) $fatal(1,"PACKET_OVERFLOW");
        end else if (x!==y*u+v || (v<0 ? -v : v)>=(y<0 ? -y : y) ||
                     (v!=0 && v[129]!=x[129]))
            $fatal(1,"PACKET_ARITH mode=%0d a=%h b=%h q=%h r=%h",mode,a,b,q,r);
    endtask

    // cut identifies the number of bytes or cycles completed before reset.
    // 0..16 receive, 17..82 calculate, 83..98 send. -1 delivers a full frame.
    task automatic packet(input [7:0] flags, input [63:0] a,b, input integer cut);
        integer k,age;
        reg held;
        reg [7:0] stall_byte;
        reg [63:0] q,r;
        k=0; age=0; held=0; q=0; r=0;
        while(k<99) begin
            advance();
            @(negedge clk);
            rst=(cut==k);
            in_valid=rst || (k<17 && random_state[1:0]!=0);
            out_ready=rst || random_state[2];
            in_byte=random_state[23:16];
            if (in_valid && k<17) begin
                if (k==0) in_byte=flags;
                else if (k<=8) in_byte=a>>(8*(k-1));
                else in_byte=b>>(8*(k-9));
            end
            @(posedge clk);
            ticks=ticks+1; age=age+1;
            if(age>500) $fatal(1,"PACKET_TIMEOUT");
            if (in_ready!==(!rst && k<17) || out_valid!==(!rst && k>=83))
                $fatal(1,"PACKET_HANDSHAKE k=%0d rst=%0d ready=%b valid=%b",k,rst,in_ready,out_valid);
            if (rst) begin
                cancels=cancels+1;
                k=99;
            end else if (k<17) begin
                if (in_valid) k=k+1;
                else holes=holes+1;
            end else if (k<83) k=k+1;
            else begin
                if ((^out_byte)===1'bx || (held && out_byte!==stall_byte))
                    $fatal(1,"PACKET_HOLD k=%0d",k);
                held=!out_ready; stall_byte=out_byte;
                if (held) stalls=stalls+1;
                else begin
                    if(k<91) q[8*(k-83)+:8]=out_byte;
                    else r[8*(k-91)+:8]=out_byte;
                    k=k+1;
                end
            end
        end
        if(cut<0) begin
            check_pair(flags[0],a,b,q,r);
            complete=complete+1;
        end
    endtask

    integer i;
    reg [63:0] x,y;
    initial begin
        // Every cut is followed by a complete new frame, so stale state is observable.
        for(i=0;i<99;i=i+1) begin
            packet(1,-7,3,i);
            packet(8'h80,64'hfffffffffffffffc,3,-1);
        end
        packet(8'hfe,64'hfffedcba98765432,1,-1);
        packet(8'hff,-64'd9007199254740995,2,-1);
        packet(1,64'h8000000000000000,-1,-1);
        packet(0,64'hffffffffffffffff,0,-1);
        packet(1,-1,0,-1);
        packet(1,0,0,-1);
        packet(1,1,64'h8000000000000000,-1);
        packet(0,1,64'hffffffffffffffff,-1);
        for(i=0;i<413;i=i+1) begin
            advance(); x=random_state;
            advance(); y=random_state;
            if (i[2]) y=y & 64'hffff;
            packet({random_state[14:8],i[0]},x,y,-1);
        end
        @(negedge clk); in_valid=0; out_ready=1;
        repeat(2) begin
            @(posedge clk);
            if (in_ready!==1 || out_valid!==0) $fatal(1,"PACKET_TAIL");
        end
        if(complete!=520 || cancels!=99 || holes==0 || stalls==0) $fatal(1,"PACKET_COVERAGE");
        $display("PACKET_STATS seed=%h ticks=%0d cancelled=%0d gaps=%0d stalls=%0d",SEED,ticks,cancels,holes,stalls);
        $display("PACKET_PASS frames=520");
        $finish;
    end
endmodule
