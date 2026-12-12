`timescale 1ns/1ps
module stream_queue_tb;
    reg clk=0, rst_n=0, in_valid=0, in_last=0, out_ready=0;
    reg [7:0] in_data=0;
    wire in_ready, out_valid, out_last;
    wire [7:0] out_data;
    skid_stage dut(.*);

    reg [8:0] queue[0:1];
    reg [8:0] stalled_input, offered_word;
    integer pushed, popped, sequence_id=0;
    bit blocked;
    integer checks=0, full_releases=0, replacements=0, stalled_ends=0, held_offers=0;
    integer source_mask, sink_mask, slot;

    task automatic reset_buffer;
        rst_n=0; in_valid=0; out_ready=0;
        #2; clk=1; #2; clk=0; #1;
        pushed=0; popped=0; blocked=0; rst_n=1;
        if ({in_ready,out_valid} !== 2'b10) $fatal(1,"reset did not flush both entries");
    endtask

    task automatic step(input bit offer, input bit ready);
        integer occupancy;
        bit put, take;
        if (!blocked) begin
            offered_word = {sequence_id[1], 8'(sequence_id*43+7)};
            {in_valid,in_last,in_data} = {offer,offered_word};
            sequence_id=sequence_id+1;
        end
        out_ready=ready;
        #2; clk=1;
        occupancy=pushed-popped;
        if (blocked && {in_valid,in_last,in_data} !== {1'b1,stalled_input}) $fatal(1,"source withdrew its blocked offer");
        if (in_ready !== (occupancy<2) || out_valid !== (occupancy!=0))
            $fatal(1,"occupancy=%0d expected_ready=%b expected_valid=%b actual=%b%b",occupancy,occupancy<2,occupancy!=0,in_ready,out_valid);
        if (occupancy>0 && {out_last,out_data} !== queue[popped%2])
            $fatal(1,"queue head=%03h actual=%03h receiver_ready=%b",queue[popped%2],{out_last,out_data},out_ready);
        put=in_valid && in_ready; take=out_valid && out_ready;
        blocked=in_valid && !in_ready;
        if (blocked) begin stalled_input={in_last,in_data}; held_offers=held_offers+1; end
        if (occupancy==2 && take) full_releases=full_releases+1;
        if (put && take) replacements=replacements+1;
        if (out_valid && !ready && out_last) stalled_ends=stalled_ends+1;
        if (take) popped=popped+1;
        if (put) begin queue[pushed%2]={in_last,in_data}; pushed=pushed+1; end
        checks=checks+1;
        #2; clk=0; #1;
    endtask

    initial begin
        for (source_mask=0;source_mask<16;source_mask=source_mask+1) begin
            for (sink_mask=0;sink_mask<16;sink_mask=sink_mask+1) begin
                reset_buffer();
                for (slot=0;slot<8;slot=slot+1)
                    step(source_mask[slot%4],sink_mask[slot%4]);
                repeat (4) step(0,1);
                if (pushed!=popped || blocked) $fatal(1,"traffic did not drain");
            end
        end
        if (!full_releases || !replacements || !stalled_ends || !held_offers) $fatal(1,"unreached traffic scenario");
        $display("SKID_HISTORIES 256 STEPS %0d FULL_RELEASES %0d REPLACEMENTS %0d STALLED_LAST %0d BLOCKED_INPUTS %0d",
            checks,full_releases,replacements,stalled_ends,held_offers);
        reset_buffer(); step(1,0); step(1,0);
        if (in_ready !== 1'b0) $fatal(1,"reset test requires a full buffer");
        reset_buffer(); step(0,1);
        $display("QUEUE_VALIDATED"); $finish;
    end
endmodule
