`timescale 1ns/1ps
module baser_serial_scoreboard_tb #(
    parameter int BLOCK_WINDOW=64,
    parameter int INVALID_LIMIT=16,
    parameter int SLIP_SETTLE=2,
    parameter bit RANDOM_PAYLOAD=1
);
    localparam int STREAM_BLOCKS=2048;
    localparam logic [31:0] PAYLOAD_SEED=32'h3a1bf275;
    logic clk=0, rst_n=0, rx_valid=0, slip_ready=0;
    logic [1:0] rx_header=0;
    wire slip_valid, block_lock, block_valid;
    baser_block_sync #(.BLOCK_WINDOW(BLOCK_WINDOW),.INVALID_LIMIT(INVALID_LIMIT),.SLIP_SETTLE(SLIP_SETTLE)) dut(.*);

    logic [65:0] stream [0:STREAM_BLOCKS-1];
    bit corrupt [0:STREAM_BLOCKS-1];
    bit [BLOCK_WINDOW-1:0] bad_samples;
    bit reference_lock, reference_slip;
    int cursor, cycle, available_from, group_samples, acquisition;
    int phases=0, slides=0, locked_blocks=0, valid_gaps=0, guard_cycles=0, waiting_slip=0, tail_losses=0, retained_groups=0;
    string scene;

    function automatic logic [31:0] xorshift(input logic [31:0] value);
        value=value^(value<<13);
        value=value^(value>>17);
        return value^(value<<5);
    endfunction

    function automatic logic wire_bit(input int position);
        int block_index, lane;
        block_index=position/66;
        lane=position%66;
        if (block_index>=STREAM_BLOCKS) $fatal(1,"Serial fixture exhausted");
        if (corrupt[block_index] && lane<2) return 0;
        return stream[block_index][lane];
    endfunction

    task automatic step(input bit valid,input bit ready,input bit unknown_header=0);
        bit legal, deliver;
        int errors;
        rx_valid=valid;
        rx_header=unknown_header ? 2'b0z : {wire_bit(cursor),wire_bit(cursor+1)};
        slip_ready=ready;
        #5;
        legal=(rx_header===2'b01 || rx_header===2'b10);
        deliver=rst_n && reference_lock && valid && legal;
        if ({block_lock,slip_valid,block_valid} !== {rst_n&&reference_lock,rst_n&&reference_slip,deliver})
            $fatal(1,"Serial scoreboard %s phase=%0d group=%0d streak=%0d expected=%b actual=%b",
                   scene,cursor%66,group_samples,acquisition,{rst_n&&reference_lock,rst_n&&reference_slip,deliver},
                   {block_lock,slip_valid,block_valid});
        if (!rst_n) begin
            reference_lock=0;
            reference_slip=0;
            acquisition=0;
            group_samples=0;
            available_from=0;
            bad_samples='0;
        end else begin
            if (deliver) begin
                if (cursor%66 != 0) $fatal(1,"Delivered a block at nonzero phase %0d",cursor%66);
                locked_blocks=locked_blocks+1;
            end
            if (!valid) valid_gaps=valid_gaps+1;
            if (reference_slip) begin
                if (ready) begin
                    reference_slip=0;
                    cursor=cursor+1;
                    slides=slides+1;
                    available_from=cycle+SLIP_SETTLE+1;
                end else waiting_slip=waiting_slip+1;
            end else if (cycle<available_from) begin
                guard_cycles=guard_cycles+1;
            end else if (valid) begin
                if (!reference_lock) begin
                    if (legal) begin
                        acquisition=acquisition+1;
                        if (acquisition==BLOCK_WINDOW) begin
                            if (cursor%66 != 0) $fatal(1,"Acquisition locked off boundary at phase %0d",cursor%66);
                            reference_lock=1;
                            group_samples=0;
                            bad_samples='0;
                        end
                    end else begin
                        acquisition=0;
                        reference_slip=1;
                    end
                end else begin
                    bad_samples[group_samples]=!legal;
                    group_samples=group_samples+1;
                    errors=$countones(bad_samples);
                    if (errors>=INVALID_LIMIT) begin
                        if (group_samples==BLOCK_WINDOW) tail_losses=tail_losses+1;
                        reference_lock=0;
                        reference_slip=1;
                        acquisition=0;
                    end else if (group_samples==BLOCK_WINDOW) begin
                        if (errors==INVALID_LIMIT-1) retained_groups=retained_groups+1;
                        group_samples=0;
                        bad_samples='0;
                    end
                end
            end
            if (valid) cursor=cursor+66;
        end
        clk=1;
        #5;
        clk=0;
        cycle=cycle+1;
    endtask

    task automatic restart(input int offset);
        rst_n=0;
        cursor=offset;
        step(0,0);
        cycle=0;
        rst_n=1;
    endtask

    task automatic acquire(input int required_slides);
        int first_slides, elapsed;
        first_slides=slides;
        elapsed=0;
        while (!reference_lock && elapsed<1500) begin
            step(cycle%11!=3 && cycle%11!=4,cycle%5>=2);
            elapsed=elapsed+1;
        end
        if (!block_lock || cursor%66!=0 || slides-first_slides!=required_slides)
            $fatal(1,"Failed serial alignment %s phase=%0d expected slips=%0d actual=%0d cycles=%0d",
                   scene,cursor%66,required_slides,slides-first_slides,elapsed);
    endtask

    initial begin : campaign
        logic [31:0] rng, lower_payload;
        logic [63:0] payload;
        int first_monitored, prior_slides;
        rng=PAYLOAD_SEED;
        for (int block_index=0; block_index<STREAM_BLOCKS; block_index=block_index+1) begin
            rng=xorshift(rng);
            lower_payload=rng;
            rng=xorshift(rng);
            payload=RANDOM_PAYLOAD ? {rng,lower_payload} : 64'b0;
            stream[block_index]={payload,block_index%2 ? 2'b01 : 2'b10};
        end

        scene="all starting phases";
        for (int offset=0; offset<66; offset=offset+1) begin
            restart(offset);
            acquire((66-offset)%66);
            step(1,0);
            phases=phases+1;
        end
        scene="two disjoint windows with a loss exactly at the second tail";
        restart(0);
        acquire(0);
        first_monitored=cursor/66;
        for (int offset=BLOCK_WINDOW-INVALID_LIMIT+1; offset<BLOCK_WINDOW; offset=offset+1)
            corrupt[first_monitored+offset]=1;
        if (INVALID_LIMIT>1) begin
            corrupt[first_monitored+BLOCK_WINDOW]=1;
            for (int offset=2*BLOCK_WINDOW-INVALID_LIMIT+1; offset<2*BLOCK_WINDOW; offset=offset+1)
                corrupt[first_monitored+offset]=1;
        end else corrupt[first_monitored+2*BLOCK_WINDOW-1]=1;
        for (int sample=0; sample<2*BLOCK_WINDOW; sample=sample+1) begin
            if (sample%5==2) step(0,1);
            step(1,0);
        end
        if (block_lock || !slip_valid || tail_losses!=1 || retained_groups<1)
            $fatal(1,"Serial boundary loss and retained-group evidence differs");
        scene="reacquire the physical stream after the last-sample error";
        prior_slides=slides;
        acquire(66);
        if (slides-prior_slides!=66) $fatal(1,"Unexpected recovery slip count");
        step(1,1);

        scene="four-state input and reset while slip is pending";
        restart(0);
        step(1,0,1);
        step(0,0);
        if (!slip_valid) $fatal(1,"Unknown sync header must request slide");
        prior_slides=slides;
        rst_n=0;
        step(1,1);
        if (slip_valid || block_lock || block_valid || slides!=prior_slides) $fatal(1,"Reset must abort a pending slip");
        if (phases!=66 || waiting_slip==0 || valid_gaps==0 || (SLIP_SETTLE>0 && guard_cycles==0))
            $fatal(1,"Serial campaign did not reach all required cases");
        $display("BASER_SERIAL window=%0d limit=%0d settle=%0d random_payload=%0d seed=%h phases=%0d slips=%0d recovery_slips=66 tail_losses=%0d retained=%0d blocks=%0d gaps=%0d guard=%0d stalled=%0d",
                 BLOCK_WINDOW,INVALID_LIMIT,SLIP_SETTLE,RANDOM_PAYLOAD,RANDOM_PAYLOAD ? PAYLOAD_SEED : 32'd0,
                 phases,slides,tail_losses,retained_groups,locked_blocks,valid_gaps,guard_cycles,waiting_slip);
        $display("BASER_SERIAL_SCOREBOARD_PASS");
        $finish;
    end
endmodule
