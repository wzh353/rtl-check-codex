`timescale 1ns/1ps
module axi_write_ids_scoreboard_tb #(
    parameter int ID_WIDTH = 2,
    parameter int DEPTH = 4,
    parameter int REQUESTS = 49
);
    logic clk=0, rst_n=0;
    logic awvalid=0, wvalid=0, wlast=0, bready=0;
    logic [ID_WIDTH-1:0] awid=0;
    logic [1:0] awresp=0;
    wire awready, wready, bvalid;
    wire [ID_WIDTH-1:0] bid;
    wire [1:0] bresp;
    axi_write_id_scheduler #(.ID_WIDTH(ID_WIDTH), .DEPTH(DEPTH)) dut(.*);
    always #5 clk=~clk;

    bit selected_before [0:REQUESTS-1];
    bit responded [0:REQUESTS-1];
    int aw_seen=0, w_packets=0, w_beats=0, beat_index=0, accepted_b=0;
    int offered=-1, selected_count=0;
    int reorder=0, reused_id=0, early_packets=0, b_stalls=0, aw_stalls=0, w_stalls=0, parallel_accepts=0;
    bit aw_taken=0, w_taken=0;

    function automatic logic [ID_WIDTH-1:0] id_for(input int sequence_index);
        id_for=ID_WIDTH'(sequence_index + sequence_index/7 + 1);
    endfunction

    function automatic logic [1:0] response_for(input int sequence_index);
        response_for=2'(sequence_index/2 + sequence_index/7);
    endfunction

    function automatic int length_for(input int sequence_index);
        length_for=(sequence_index+1)%4+1;
    endfunction

    always @(posedge clk) begin : scoreboard
        int next_offer;
        bit bypassed, duplicate_outstanding;
        if (rst_n) begin
            if (awready !== (aw_seen-selected_count < DEPTH))
                $fatal(1,"Scoreboard AW capacity expected depth=%0d accepted=%0d offered=%0d",DEPTH,aw_seen,selected_count);
            if (wready !== (w_packets-aw_seen < DEPTH))
                $fatal(1,"Scoreboard W capacity expected depth=%0d addresses=%0d packets=%0d",DEPTH,aw_seen,w_packets);
            if (bvalid !== (offered >= 0))
                $fatal(1,"Scoreboard BVALID does not match the eligible offer index=%0d",offered);
            if (offered >= 0 && ({bid,bresp} !== {id_for(offered),response_for(offered)}))
                $fatal(1,"Scoreboard response index=%0d expected ID=%0d BRESP=%0d actual ID=%0d BRESP=%0d",
                       offered,id_for(offered),response_for(offered),bid,bresp);

            if (bvalid && bready) begin
                bypassed=0;
                for (int older=0; older<offered; older=older+1) begin
                    if (!responded[older]) begin
                        if (id_for(older) == id_for(offered))
                            $fatal(1,"Scoreboard overtook same-ID address %0d with %0d",older,offered);
                        bypassed=1;
                    end
                end
                if (bypassed) reorder=reorder+1;
                responded[offered]=1;
                accepted_b=accepted_b+1;
            end
            if (!bvalid || bready) begin
                next_offer=-1;
                for (int entry=0; entry<aw_seen && entry<w_packets; entry=entry+1) begin
                    if (!selected_before[entry] && (next_offer < 0 || id_for(entry) < id_for(next_offer)))
                        next_offer=entry;
                end
                offered=next_offer;
                if (offered >= 0) begin
                    selected_before[offered]=1;
                    selected_count=selected_count+1;
                end
            end

            aw_taken=awvalid && awready;
            w_taken=wvalid && wready;
            if (aw_taken && w_taken) parallel_accepts=parallel_accepts+1;
            if (awvalid && !awready) aw_stalls=aw_stalls+1;
            if (wvalid && !wready) w_stalls=w_stalls+1;
            if (bvalid && !bready) b_stalls=b_stalls+1;
            if (aw_taken) begin
                if (awid !== id_for(aw_seen) || awresp !== response_for(aw_seen))
                    $fatal(1,"Scoreboard address stimulus differs at %0d",aw_seen);
                duplicate_outstanding=0;
                for (int older=0; older<aw_seen; older=older+1) begin
                    if (!responded[older] && id_for(older) == awid) duplicate_outstanding=1;
                end
                if (duplicate_outstanding) reused_id=reused_id+1;
                aw_seen=aw_seen+1;
            end
            if (w_taken) begin
                if (wlast !== (beat_index == length_for(w_packets)-1))
                    $fatal(1,"Scoreboard WLAST stimulus differs at packet %0d beat %0d",w_packets,beat_index);
                w_beats=w_beats+1;
                if (wlast) begin
                    if (w_packets >= aw_seen) early_packets=early_packets+1;
                    w_packets=w_packets+1;
                    beat_index=0;
                end else begin
                    beat_index=beat_index+1;
                end
            end
        end
    end

    initial begin : stimulus
        int cycle;
        int expected_beats;
        repeat (2) @(negedge clk);
        rst_n=1;
        cycle=0;
        while (cycle<1200 && accepted_b<REQUESTS) begin
            if (!awvalid || aw_taken) begin
                awvalid=cycle>=23 && aw_seen<REQUESTS && ((cycle+aw_seen)%5 != 1);
                awid=id_for(aw_seen);
                awresp=response_for(aw_seen);
            end
            if (!wvalid || w_taken) begin
                wvalid=w_packets<REQUESTS && ((cycle+2*w_packets)%7 != 2);
                wlast=beat_index==length_for(w_packets)-1;
            end
            bready=cycle>44 && (cycle%17>7 || cycle%11==0);
            @(negedge clk);
            cycle=cycle+1;
        end
        awvalid=0; wvalid=0; bready=1;
        repeat (4) @(negedge clk);
        expected_beats=0;
        for (int request=0; request<REQUESTS; request=request+1) expected_beats=expected_beats+length_for(request);
        if (aw_seen!=REQUESTS || w_packets!=REQUESTS || accepted_b!=REQUESTS || w_beats!=expected_beats ||
            reorder==0 || reused_id==0 || early_packets==0 || b_stalls==0 || aw_stalls==0 || w_stalls==0 || parallel_accepts==0)
            $fatal(1,"Incomplete scoreboard AW=%0d W=%0d B=%0d reorder=%0d reused=%0d early=%0d B_stall=%0d AW_stall=%0d W_stall=%0d parallel=%0d",
                   aw_seen,w_packets,accepted_b,reorder,reused_id,early_packets,b_stalls,aw_stalls,w_stalls,parallel_accepts);
        $display("WRITE_IDS_SCOREBOARD depth=%0d ids=%0d addresses=%0d beats=%0d responses=%0d reordered=%0d same_id_overlap=%0d early_w=%0d b_stalls=%0d aw_stalls=%0d w_stalls=%0d concurrent=%0d",
                 DEPTH,2**ID_WIDTH,aw_seen,w_beats,accepted_b,reorder,reused_id,early_packets,b_stalls,aw_stalls,w_stalls,parallel_accepts);
        $display("AXI_WRITE_IDS_SCOREBOARD_PASS");
        $finish;
    end
endmodule
