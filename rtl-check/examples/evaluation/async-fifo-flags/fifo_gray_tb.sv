`timescale 1ns/1ps
module fifo_gray_tb #(parameter integer HOLD_HIGH=1);
    localparam [1:0] W=2'b10, R=2'b01, BOTH=2'b11;
    reg wclk=0, rclk=0, rst_n=1, wreq=0, rreq=0;
    reg [7:0] wdata=0;
    wire wfull, rempty;
    wire [7:0] rdata;
    async_fifo4 dut(.*);

    // Count accepted transactions without wrapping. Only encode at the comparison.
    integer writes, reads, w_seen1, w_seen2, r_seen1, r_seen2;
    reg [7:0] words [0:3];
    reg [7:0] held;
    reg full_ref, empty_ref, park_high=0;
    integer w_edges=0, r_edges=0, both_edges=0, accepted=0, delivered=0;
    integer write_stalls=0, read_stalls=0;
    event driven, write_checked, read_checked;
    string scene;

    function automatic [2:0] gray(input [2:0] n);
        case (n)
            0: gray=3'b000;
            1: gray=3'b001;
            2: gray=3'b011;
            3: gray=3'b010;
            4: gray=3'b110;
            5: gray=3'b111;
            6: gray=3'b101;
            7: gray=3'b100;
            default: gray=3'bxxx;
        endcase
    endfunction
    wire [2:0] wp=gray(writes[2:0]), rp=gray(reads[2:0]);
    wire [2:0] ws1=gray(w_seen1[2:0]), ws2=gray(w_seen2[2:0]);
    wire [2:0] rs1=gray(r_seen1[2:0]), rs2=gray(r_seen2[2:0]);

    always @(posedge wclk) begin
        -> write_checked;
        if ({wfull,dut.wb,dut.wgray,dut.rg1,dut.rg2} !== {full_ref,writes[2:0],wp,rs1,rs2})
            $fatal(1,"write %s expected full/bin/gray/rg1/rg2=%b/%d/%b/%b/%b got %b/%d/%b/%b/%b",
                   scene,full_ref,writes[2:0],wp,rs1,rs2,wfull,dut.wb,dut.wgray,dut.rg1,dut.rg2);
        w_edges=w_edges+1;
    end

    always @(posedge rclk) begin
        -> read_checked;
        if ({rempty,dut.rb,dut.rgray,dut.wg1,dut.wg2,rdata} !== {empty_ref,reads[2:0],rp,ws1,ws2,held})
            $fatal(1,"read %s expected empty/bin/gray/wg1/wg2/held=%b/%d/%b/%b/%b/%h got %b/%d/%b/%b/%b/%h",
                   scene,empty_ref,reads[2:0],rp,ws1,ws2,held,rempty,dut.rb,dut.rgray,dut.wg1,dut.wg2,rdata);
        r_edges=r_edges+1;
    end

    task automatic clear_reference;
        writes=0; reads=0; w_seen1=0; w_seen2=0; r_seen1=0; r_seen2=0;
        held=0; full_ref=0; empty_ref=1;
    endtask

    task automatic tick(input [1:0] clocks, input bit offer, take, input [7:0] data,
                        input string label);
        bit put, get;
        scene=label;
        {wreq,rreq,wdata}={offer,take,data};
        put=rst_n && clocks[1] && offer && !full_ref;
        get=rst_n && clocks[0] && take && !empty_ref;
        if (put && writes-reads>=4) $fatal(1,"reference overflow");
        if (get && reads==writes) $fatal(1,"reference underflow");
        if (clocks==BOTH) both_edges++;
        if (clocks[1] && offer && full_ref) write_stalls++;
        if (clocks[0] && take && empty_ref) read_stalls++;
        -> driven;
        #5; {wclk,rclk}=clocks;
        #1;
        // Both synchronizers sample the old counters, including coincident edges.
        if (rst_n && clocks[1]) begin
            full_ref=(writes+put-r_seen2==4);
            r_seen2=r_seen1;
            r_seen1=reads;
        end
        if (rst_n && clocks[0]) begin
            empty_ref=(reads+get==w_seen2);
            w_seen2=w_seen1;
            w_seen1=writes;
        end
        if (get) begin
            held=words[reads%4];
            reads++;
            delivered++;
        end
        if (put) begin
            words[writes%4]=data;
            writes++;
            accepted++;
        end
        if (!park_high) {wclk,rclk}=0;
        #4;
    endtask

    task automatic burst(input integer n, input [7:0] base);
        for (integer i=0; i<n; i++) tick(W,1,0,base+i,"writes while read clock stopped");
        repeat (3) tick(R,0,1,0,"wait for empty to clear");
        repeat (n) tick(R,0,1,0,"reads while write clock stopped");
        repeat (3) tick(W,0,0,0,"return read pointer");
        if (writes!=reads || !empty_ref) $fatal(1,"incomplete burst");
    endtask

    initial begin
        if (HOLD_HIGH!=0 && HOLD_HIGH!=1) $fatal(1,"invalid stopped clock level");
        clear_reference();
        #1; rst_n=0;
        #4; tick(BOTH,0,0,0,"initial reset");
        rst_n=1;
        for (integer i=0; i<4; i++) tick(W,1,0,8'h10+i,"fill while read clock stopped");
        tick(W,1,0,8'hde,"reject full write");
        repeat (3) tick(R,0,1,0,"wait for four writes");
        repeat (4) tick(R,0,1,0,"drain four words");
        tick(R,0,1,0,"reject empty read");
        repeat (3) tick(W,1,0,8'hdf,"wait for full to clear");

        burst(1,8'h20);
        burst(3,8'h30); // 5 -> 0, Gray 111 -> 000, in each destination domain.
        burst(2,8'h40);
        tick(W,1,0,8'h51,"first word before overlap");
        tick(W,1,0,8'h52,"second word before overlap");
        repeat (3) tick(R,0,1,0,"publish two words");
        tick(BOTH,1,1,8'h53,"first simultaneous transfer");
        tick(BOTH,1,1,8'h54,"second simultaneous transfer");
        park_high=HOLD_HIGH;
        tick(BOTH,1,1,8'hde,"blocked before stopped reset");
        park_high=0;
        if (writes!=14 || reads!=12 || !full_ref || !empty_ref)
            $fatal(1,"expected two outstanding words and both conservative flags");
        // Neither clock rises during this entire low pulse. A gated clock made
        // by ANDing reset with a held-high clock would create an extra edge.
        rst_n=0;
        clear_reference();
        #2; rst_n=1;
        #1; {wreq,rreq}=0;
        #1; {wclk,rclk}=0;
        #6;
        tick(BOTH,1,1,8'ha6,"fresh write blocked read");
        repeat (3) tick(R,0,1,0,"wait for fresh word");
        tick(R,0,1,0,"take fresh word");
        repeat (3) tick(BOTH,0,1,0,"check retained fresh word");
        if (accepted!=15 || delivered!=13 || writes!=1 || reads!=1 || held!=8'ha6 ||
            w_edges!=33 || r_edges!=38 || both_edges!=8 ||
            write_stalls!=5 || read_stalls!=24)
            $fatal(1,"coverage w=%0d r=%0d both=%0d put=%0d get=%0d blocked=%0d/%0d",
                   w_edges,r_edges,both_edges,accepted,delivered,write_stalls,read_stalls);
        $display("GRAY_PASS high=%0d write=%0d read=%0d both=%0d accepted=%0d delivered=%0d discarded=2",
                 HOLD_HIGH,w_edges,r_edges,both_edges,accepted,delivered);
        $finish;
    end
endmodule
