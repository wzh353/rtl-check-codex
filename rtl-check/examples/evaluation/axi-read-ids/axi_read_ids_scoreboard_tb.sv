`timescale 1ns/1ps
module axi_read_ids_scoreboard_tb #(
    parameter int ID_WIDTH = 2,
    parameter int DEPTH = 4,
    parameter int REQUESTS = 43
);
    localparam int ID_COUNT=2**ID_WIDTH;
    logic clk=0, rst_n=0, arvalid=0, rready=0;
    logic [ID_WIDTH-1:0] arid=0;
    logic [31:0] araddr=0;
    logic [7:0] arlen=0;
    logic [2:0] arsize=0;
    wire arready, rvalid, rlast;
    wire [ID_WIDTH-1:0] rid;
    wire [31:0] rdata;
    wire [1:0] rresp;
    axi_read_id_scheduler #(.ID_WIDTH(ID_WIDTH),.DEPTH(DEPTH)) dut(.*);
    always #5 clk=~clk;

    int next_beat [0:REQUESTS-1];
    bit completed [0:REQUESTS-1];
    int seen=0, retired=0, accepted=0, received=0;
    int offered=-1, offered_beat=0, last_id=ID_COUNT-1, previous_accepted=-1;
    int interleaved=0, same_id_overlap=0, ar_stalls=0, r_stalls=0, errors=0, max256=0, narrow=0;
    bit ar_taken=0;

    function automatic logic [ID_WIDTH-1:0] id_for(input int request);
        return ID_WIDTH'(request+request/5+1);
    endfunction
    function automatic int length_for(input int request);
        return request==4 ? 256 : request%7+1;
    endfunction
    function automatic logic [2:0] size_for(input int request);
        return request==4 ? 3'd2 : 3'(request%3);
    endfunction
    function automatic logic [31:0] start_for(input int request);
        return 4096*(request+1)+256+(13*request+3)%32;
    endfunction
    function automatic logic [31:0] beat_address(input int request,input int beat);
        int bytes_per_beat;
        logic [31:0] origin;
        origin=start_for(request);
        bytes_per_beat=2**size_for(request);
        return beat==0 ? origin : origin-(origin%bytes_per_beat)+beat*bytes_per_beat;
    endfunction

    always @(posedge clk) begin : reference
        int choice, priority_index, candidate_rank;
        bit overlap;
        logic [31:0] position, expected_word;
        if (rst_n) begin
            if (arready !== (seen-retired<DEPTH))
                $fatal(1,"Scoreboard AR capacity depth=%0d addresses=%0d retired=%0d",DEPTH,seen,retired);
            if (rvalid !== (offered>=0))
                $fatal(1,"Scoreboard RVALID differs from offered request %0d beat %0d",offered,offered_beat);
            if (offered>=0) begin
                position=beat_address(offered,offered_beat);
                expected_word=(position/4*4)^32'hc39e5a17;
                if (rid !== id_for(offered) || rdata !== expected_word || rresp !== position[5:4] ||
                    rlast !== (offered_beat==length_for(offered)-1))
                    $fatal(1,"Scoreboard request=%0d beat=%0d address=%h expected RID=%0d data=%h response=%0d last=%b actual RID=%0d data=%h response=%0d last=%b",
                           offered,offered_beat,position,id_for(offered),expected_word,position[5:4],offered_beat==length_for(offered)-1,rid,rdata,rresp,rlast);
                if (rready) begin
                    received=received+1;
                    if (rresp!=0) errors=errors+1;
                    if (previous_accepted>=0 && offered!=previous_accepted && !completed[previous_accepted])
                        interleaved=interleaved+1;
                    if (rlast) begin
                        completed[offered]=1;
                        accepted=accepted+1;
                        if (length_for(offered)==256) max256=max256+1;
                    end
                    previous_accepted=offered;
                end else r_stalls=r_stalls+1;
            end
            if (!rvalid || rready) begin
                choice=-1;
                priority_index=ID_COUNT;
                for (int request=0; request<seen; request=request+1) begin
                    candidate_rank=(int'(id_for(request))-last_id-1+ID_COUNT)%ID_COUNT;
                    if (next_beat[request]<length_for(request) && candidate_rank<priority_index) begin
                        choice=request;
                        priority_index=candidate_rank;
                    end
                end
                offered=choice;
                if (offered>=0) begin
                    last_id=int'(id_for(offered));
                    offered_beat=next_beat[offered];
                    next_beat[offered]=next_beat[offered]+1;
                    if (next_beat[offered]==length_for(offered)) retired=retired+1;
                end
            end
            ar_taken=arvalid && arready;
            if (arvalid && !arready) ar_stalls=ar_stalls+1;
            if (ar_taken) begin
                if (arid !== id_for(seen) || araddr !== start_for(seen) || arlen !== 8'(length_for(seen)-1) || arsize !== size_for(seen))
                    $fatal(1,"Scoreboard AR input differs at request %0d",seen);
                overlap=0;
                for (int older=0; older<seen; older=older+1)
                    if (!completed[older] && id_for(older)==arid) overlap=1;
                if (overlap) same_id_overlap=same_id_overlap+1;
                if (arsize<2) narrow=narrow+1;
                seen=seen+1;
            end
        end
    end

    initial begin : stimulus
        int cycle;
        int expected_beats;
        for (int request=0; request<REQUESTS; request=request+1) next_beat[request]=0;
        repeat (2) @(negedge clk);
        rst_n=1;
        cycle=0;
        while (cycle<2400 && accepted<REQUESTS) begin
            if (!arvalid || ar_taken) begin
                arvalid=seen<REQUESTS && (cycle+2*seen)%7!=3;
                arid=id_for(seen);
                araddr=start_for(seen);
                arlen=8'(length_for(seen)-1);
                arsize=size_for(seen);
            end
            rready=cycle>25 && (cycle%17>5 || cycle%13==0);
            @(negedge clk);
            cycle=cycle+1;
        end
        arvalid=0; rready=1;
        repeat (4) @(negedge clk);
        expected_beats=0;
        for (int request=0; request<REQUESTS; request=request+1) expected_beats=expected_beats+length_for(request);
        if (seen!=REQUESTS || accepted!=REQUESTS || received!=expected_beats || max256!=1 ||
            interleaved==0 || same_id_overlap==0 || ar_stalls==0 || r_stalls==0 || errors==0 || narrow==0)
            $fatal(1,"Incomplete read scoreboard AR=%0d finished=%0d beats=%0d interleaved=%0d same_id=%0d max256=%0d",seen,accepted,received,interleaved,same_id_overlap,max256);
        $display("READ_IDS_SCOREBOARD depth=%0d ids=%0d addresses=%0d beats=%0d completed=%0d interleaved=%0d same_id_overlap=%0d narrow=%0d errors=%0d ar_stalls=%0d r_stalls=%0d max256=%0d",
                 DEPTH,ID_COUNT,seen,received,accepted,interleaved,same_id_overlap,narrow,errors,ar_stalls,r_stalls,max256);
        $display("AXI_READ_IDS_SCOREBOARD_PASS");
        $finish;
    end
endmodule
