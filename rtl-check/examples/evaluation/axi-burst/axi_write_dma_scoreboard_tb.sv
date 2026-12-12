`timescale 1ns/1ps
module axi_write_dma_scoreboard_tb #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 3
);
    localparam integer DATA_BITS = 8*DATA_BYTES;
    reg clk=0, rst_n=1;
    reg req_valid=0, s_valid=0, awready=0, wready=0, bvalid=0, status_ready=0;
    reg [31:0] req_addr=0;
    reg [15:0] req_bytes=0;
    reg [DATA_BITS-1:0] s_data=0;
    reg [DATA_BYTES-1:0] s_keep=0;
    reg [1:0] bresp=0;
    wire req_ready, s_ready, awvalid, wvalid, wlast, bready, status_valid;
    wire [31:0] awaddr;
    wire [DATA_BITS-1:0] wdata;
    wire [7:0] awlen;
    wire [2:0] awsize;
    wire [1:0] awburst, status_code, status_resp;
    wire [DATA_BYTES-1:0] wstrb;
    axi_write_dma #(.DATA_BYTES(DATA_BYTES),.MAX_BURST_BEATS(MAX_BURST_BEATS)) dut(.*);
    always #5 clk = !clk;

    integer descriptors=0, positions=0, enabled_bytes=0, address_first=0, data_first=0;
    integer aw_count=0, w_count=0, b_count=0, source_stalls=0, zero_beats=0, burst256=0, unknown_bytes=0;

    function automatic [7:0] byte_at(input integer id, index);
        byte_at = 8'(id*31 + index*17 + 19);
        if (id==2 && index==2) byte_at=8'b10xz0110;
    endfunction

    function automatic bit enabled(input integer id, index);
        enabled = id==2 && index==2 || (id!=19 && (index+id)%5!=1);
    endfunction

    function automatic integer smaller(input integer left, right);
        smaller = left<right ? left : right;
    endfunction

    task automatic write_descriptor(input [31:0] address, input integer length, id);
        reg [31:0] burst_addr;
        reg [39:0] saved_aw;
        reg [DATA_BITS+DATA_BYTES:0] saved_w;
        reg [DATA_BITS-1:0] want_word;
        reg [DATA_BYTES-1:0] want_keep;
        reg [1:0] response, first_error;
        bit done, source_pending, aw_seen, aw_stall, w_stall;
        bit address_fire, data_fire;
        integer remaining, sent, written, burst_id, offset, payload, beats, beat_index, used_in_burst;
        integer phase_age, start_lane, use_lanes, input_lanes, slot;
        @(negedge clk);
        req_valid=1; req_addr=address; req_bytes=16'(length);
        @(posedge clk);
        if (req_ready !== 1'b1) $fatal(1,"Descriptor %0d was not accepted from idle",id);
        remaining=length; sent=0; written=0; burst_id=0; first_error=0;
        done=0; source_pending=0; aw_seen=0; aw_stall=0; w_stall=0;
        beat_index=0; used_in_burst=0; phase_age=0;

        for (integer cycle=0; !done && cycle<20000; cycle=cycle+1) begin
            @(negedge clk);
            req_valid=0;
            burst_addr=address+32'(length-remaining);
            offset=int'(burst_addr & (DATA_BYTES-1));
            payload=smaller(remaining,smaller(4096-int'(burst_addr[11:0]),MAX_BURST_BEATS*DATA_BYTES-offset));
            beats=(payload+offset+DATA_BYTES-1)/DATA_BYTES;
            start_lane=beat_index==0 ? offset : 0;
            use_lanes=smaller(payload-used_in_burst,DATA_BYTES-start_lane);

            input_lanes=smaller(length-sent,DATA_BYTES);
            if (!source_pending && input_lanes>0 && cycle%7!=3) begin
                source_pending=1;
                s_data='1; s_keep='1;
                for (integer lane=0; lane<input_lanes; lane=lane+1) begin
                    s_data[8*lane +: 8]=byte_at(id,sent+lane);
                    s_keep[lane]=enabled(id,sent+lane);
                end
            end
            s_valid=source_pending;

            awready=remaining!=0 && !aw_seen && cycle%4!=1 &&
                    ((id+burst_id)%2!=0 || beat_index!=0);
            wready=remaining!=0 && beat_index<beats && cycle%5!=2 &&
                   ((id+burst_id)%2==0 || aw_seen);
            if (remaining!=0 && aw_seen && beat_index==beats) phase_age=phase_age+1;
            bvalid=phase_age>=3;
            response=0;
            if (id%4==0) response=burst_id==0 ? 2'd2 : 2'd3;
            else if (id%5==0 && remaining==payload) response=2'd3;
            bresp=response;
            status_ready=cycle%5==4;

            @(posedge clk);
            address_fire=awvalid && awready;
            data_fire=wvalid && wready;
            if (req_ready !== 1'b0) $fatal(1,"Descriptor %0d was interrupted by a new request",id);
            if (status_valid !== (remaining==0))
                $fatal(1,"Descriptor %0d completion does not follow final B remaining=%0d",id,remaining);
            if (bready && (remaining==0 || !aw_seen || beat_index!=beats))
                $fatal(1,"Descriptor %0d opened B before accepting AW and all W",id);

            if (aw_stall && (!awvalid || {awaddr,awlen} !== saved_aw))
                $fatal(1,"AW changed while stalled for descriptor %0d",id);
            if (w_stall && (!wvalid || {wdata,wstrb,wlast} !== saved_w))
                $fatal(1,"W changed while stalled for descriptor %0d",id);
            aw_stall=awvalid && !awready;
            w_stall=wvalid && !wready;
            saved_aw={awaddr,awlen};
            saved_w={wdata,wstrb,wlast};

            if (awvalid) begin
                if (remaining==0 || aw_seen || {awaddr,awlen,awsize,awburst} !== {burst_addr,8'(beats-1),3'($clog2(DATA_BYTES)),2'b01})
                    $fatal(1,"Descriptor %0d burst %0d expected address=%h beats=%0d got address=%h len=%0d",id,burst_id,burst_addr,beats,awaddr,awlen);
                if ((int'(awaddr[11:0])-offset) + beats*DATA_BYTES > 4096)
                    $fatal(1,"AW crosses a page");
            end

            if (wvalid) begin
                if (remaining==0 || beat_index>=beats || written+use_lanes>sent)
                    $fatal(1,"W invented data for descriptor %0d burst %0d beat %0d",id,burst_id,beat_index);
                want_word='0; want_keep='0;
                for (integer lane=start_lane; lane<start_lane+use_lanes; lane=lane+1) begin
                    slot=written+lane-start_lane;
                    want_word[8*lane +: 8]=byte_at(id,slot);
                    want_keep[lane]=enabled(id,slot);
                end
                if ({wdata,wstrb,wlast} !== {want_word,want_keep,(beat_index==beats-1)})
                    $fatal(1,"W mismatch descriptor=%0d burst=%0d beat=%0d expected data=%b strobe=%h last=%b got data=%b strobe=%h last=%b",
                           id,burst_id,beat_index,want_word,want_keep,beat_index==beats-1,wdata,wstrb,wlast);
            end
            if (data_fire) begin
                if (!aw_seen && !address_fire) data_first=data_first+1;
                if (wstrb=='0) zero_beats=zero_beats+1;
                for (integer lane=0; lane<DATA_BYTES; lane=lane+1) begin
                    if (wstrb[lane]) begin
                        enabled_bytes=enabled_bytes+1;
                        if ((^wdata[8*lane +: 8]) === 1'bx) unknown_bytes=unknown_bytes+1;
                    end
                end
                written=written+use_lanes;
                used_in_burst=used_in_burst+use_lanes;
                beat_index=beat_index+1;
                w_count=w_count+1;
            end
            if (address_fire) begin
                if (beat_index==0) address_first=address_first+1;
                if (beats==256) burst256=burst256+1;
                aw_seen=1;
                aw_count=aw_count+1;
            end
            if (s_valid && !s_ready) source_stalls=source_stalls+1;
            if (s_valid && s_ready) begin
                if (sent-written+input_lanes>2*DATA_BYTES)
                    $fatal(1,"Source exceeds two-word capacity for descriptor %0d",id);
                sent=sent+input_lanes;
                source_pending=0;
            end
            if (bvalid && bready) begin
                if (used_in_burst!=payload) $fatal(1,"Wrong useful byte count before accepting B");
                if (first_error==0) first_error=bresp;
                remaining=remaining-payload;
                aw_seen=0; beat_index=0; used_in_burst=0; phase_age=0;
                burst_id=burst_id+1;
                b_count=b_count+1;
            end
            if (status_valid) begin
                if (status_code !== (first_error==0 ? 2'd0 : 2'd1) || status_resp !== first_error)
                    $fatal(1,"Descriptor %0d expected response=%0d got status=%0d response=%0d",id,first_error,status_code,status_resp);
                if (status_ready) done=1;
            end
        end
        if (!done || sent!=length || written!=length || aw_count!=b_count)
            $fatal(1,"Descriptor %0d did not complete all handshakes",id);
        descriptors=descriptors+1;
        positions=positions+written;
    endtask

    initial begin
        #1; rst_n=0;
        repeat (2) @(negedge clk);
        #1; rst_n=1;
        write_descriptor(32'h00000ffd,8,1);
        write_descriptor(32'h00000201,5,2);
        for (integer i=0; i<14; i=i+1)
            write_descriptor(32'h00004000+32'(i*4096+4090-(i%5)),9+i*9,3+i);
        write_descriptor(32'h00090000,1024,17);
        write_descriptor(32'h0000c010,1,19);
        write_descriptor(32'hfffffff8,8,20);
        @(negedge clk); req_valid=0; s_valid=0; awready=0; wready=0; bvalid=0;
        repeat (4) @(posedge clk);
        if (address_first==0 || data_first==0 || source_stalls==0 || zero_beats==0 || unknown_bytes!=1 ||
            (MAX_BURST_BEATS==256 && DATA_BYTES==4 && burst256!=1) || awvalid || wvalid || bready || status_valid)
            $fatal(1,"Incomplete history: AW first=%0d W first=%0d stalls=%0d zero strobes=%0d four-state bytes=%0d 256 beats=%0d active=%b",
                   address_first,data_first,source_stalls,zero_beats,unknown_bytes,burst256,{awvalid,wvalid,bready,status_valid});
        $display("WRITE_DMA_SCOREBOARD_PASS width=%0d max=%0d descriptors=%0d positions=%0d enabled=%0d aw=%0d w=%0d b=%0d aw_first=%0d w_first=%0d stalls=%0d zero=%0d xz=%0d max256=%0d",
                 DATA_BYTES,MAX_BURST_BEATS,descriptors,positions,enabled_bytes,aw_count,w_count,b_count,address_first,data_first,source_stalls,zero_beats,unknown_bytes,burst256);
        $finish;
    end
endmodule
