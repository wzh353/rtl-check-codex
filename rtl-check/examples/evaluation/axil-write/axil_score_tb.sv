`timescale 1ns/1ps
module axil_score_tb;
    localparam N=16, ROUNDS=64;
    reg clk=0, rst_n=0, awvalid=0, wvalid=0, bready=0;
    reg [3:0] awaddr=0, wstrb=0;
    reg [31:0] wdata=0;
    wire awready,wready,bvalid;
    wire [1:0] bresp;
    wire [31:0] reg0,reg1;
    axil_write dut(.*);
    always #5 clk=!clk;

    reg [3:0] addresses[0:N-1], strobes[0:N-1];
    reg [31:0] words[0:N-1], bank[0:1], mask;
    reg [1:0] responses[0:N-1];
    integer a,w,issued,retired,i,cycles,epoch,seed,seed_arg;
    integer aw_leads=0,w_leads=0,stalls=0,replaces=0,zeros=0,errors=0;
    reg [31:0] rng;
    reg av_held=0,wv_held=0;
    task automatic reset_model;
        a=0; w=0; issued=0; retired=0; bank[0]=0; bank[1]=0; av_held=0; wv_held=0;
    endtask
    task automatic tick;
        @(posedge clk);
        if (!rst_n) reset_model();
        else begin
            if (awready !== (a==issued) || wready !== (w==issued) || bvalid !== (issued!=retired))
                $fatal(1,"slot accounting epoch=%0d AW=%0d W=%0d pairs=%0d B=%0d",epoch,a,w,issued,retired);
            if (reg0 !== bank[0] || reg1 !== bank[1] || (bvalid && bresp !== responses[retired]))
                $fatal(1,"write scoreboard epoch=%0d pair=%0d response=%0d registers=%h/%h expected=%h/%h",epoch,issued,retired,reg0,reg1,bank[0],bank[1]);
            if (bvalid && !bready) stalls=stalls+1;
            if (bvalid && bready) retired=retired+1;
            if (issued<a && issued<w && retired==issued) begin
                if (bvalid) replaces=replaces+1;
                responses[issued]=(addresses[issued]==0 || addresses[issued]==4) ? 0 : 2;
                if (responses[issued]==0) begin
                    for (i=0;i<4;i=i+1) mask[8*i+:8]={8{strobes[issued][i]}};
                    bank[addresses[issued][2]]=(bank[addresses[issued][2]] & ~mask) | (words[issued] & mask);
                end else errors=errors+1;
                if (strobes[issued]==0) zeros=zeros+1;
                issued=issued+1;
            end
            if (awvalid && awready) begin addresses[a]=awaddr; a=a+1; end
            if (wvalid && wready) begin words[w]=wdata; strobes[w]=wstrb; w=w+1; end
            if (a>w) aw_leads=aw_leads+1;
            if (w>a) w_leads=w_leads+1;
            av_held=awvalid && !awready;
            wv_held=wvalid && !wready;
        end
    endtask

    initial begin
        if (!$value$plusargs("AXIL_SEED=%d",seed_arg)) seed_arg=5317;
        seed=seed_arg; rng=seed ? seed : 1;
        for (epoch=0;epoch<ROUNDS;epoch=epoch+1) begin
            @(negedge clk); rst_n=0; awvalid=0; wvalid=0; tick();
            // Leave a response blocked and one half buffered, alternating which half. Reset cancels both.
            @(negedge clk); rst_n=1; awvalid=1; wvalid=1; awaddr=0; wdata=epoch+1; wstrb=15; bready=0; tick();
            @(negedge clk); awvalid=0; wvalid=0; tick();
            @(negedge clk); awvalid=epoch[0]; wvalid=!epoch[0]; tick();
            @(negedge clk); rst_n=0; awvalid=1; wvalid=1; tick();
            cycles=0;
            while (retired<N) begin
                @(negedge clk); rst_n=1;
                rng=rng ^ (rng<<13); rng=rng ^ (rng>>17); rng=rng ^ (rng<<5);
                if (!av_held) begin awvalid=(a<N) && rng[0]; awaddr=awvalid ? 4*((a+epoch)%3) : rng[7:4]; end
                if (!wv_held) begin
                    wvalid=(w<N) && rng[13];
                    wdata=rng ^ (32'h070b0d11*w);
                    wstrb=wvalid ? (w+epoch)%16 : rng[11:8];
                end
                bready=rng[3] && rng[25];
                tick();
                cycles=cycles+1;
                if (cycles>800) $fatal(1,"scoreboard drain timeout epoch=%0d seed=%0d",epoch,seed);
            end
            @(negedge clk); awvalid=0; wvalid=0; bready=1; tick();
            if (a!=N || w!=N || issued!=N) $fatal(1,"unexpected accepted counts");
        end
        if (!aw_leads || !w_leads || !stalls || !replaces || !zeros || !errors) $fatal(1,"missing coverage");
        $display("AXIL_SCORE seed=%0d writes=%0d resets_with_pending=%0d aw_leads=%0d w_leads=%0d stalls=%0d replacements=%0d zero=%0d errors=%0d",
            seed,ROUNDS*N,ROUNDS,aw_leads,w_leads,stalls,replaces,zeros,errors);
        $display("SCORE_PASS"); $finish;
    end
endmodule
