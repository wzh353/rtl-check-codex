`timescale 1ns/1ps
module baser_block_lock_tb;
    logic clk=0, rst_n=1, rx_valid=0, slip_ready=0;
    logic [1:0] rx_header=0;
    wire slip_valid, block_lock, block_valid;
    wire always_ready=1'b1;
    baser_block_sync_compact dut(.*);

    string scene;
    logic [2:0] expected;
    event driven, checked;
    integer checks=0, slips=0, blocks=0;

    task automatic tick(input string label,input logic valid,input logic [1:0] header,
                        input logic ready,input logic [2:0] controls);
        scene=label; rx_valid=valid; rx_header=header; slip_ready=ready; expected=controls;
        -> driven;
        #5; clk=1;
        #5; clk=0;
    endtask

    always @(posedge clk) begin
        -> checked;
        if ({block_lock,slip_valid,block_valid} !== expected)
            $fatal(1,"%s expected lock/slip/block=%b actual=%b",scene,expected,{block_lock,slip_valid,block_valid});
        checks=checks+1;
        if (slip_valid && slip_ready) slips=slips+1;
        if (block_valid) blocks=blocks+1;
    end

    initial begin
        #1; rst_n=0;
        tick("Reset the block synchronizer",0,2'b00,0,3'b000);
        rst_n=1;
        tick("Invalid pins with RX valid low leave search unmodified",0,2'b00,0,3'b000);
        tick("An invalid sampled sync header requests a new phase",1,2'b00,0,3'b000);
        tick("Keep a pending slip while a legal header is presented",1,2'b01,0,3'b010);
        tick("Keep the same slip while an illegal header is presented",1,2'b11,0,3'b010);
        tick("The SERDES model accepts the first one-bit slip",1,2'b00,1,3'b010);
        tick("Ignore the first settling clock despite RX valid",1,2'b00,1,3'b000);
        tick("The second settling clock counts even without RX valid",0,2'b00,1,3'b000);
        for (int sample=1; sample<=8; sample=sample+1) begin
            if (sample==4)
                tick("An invalid pin value in a bubble does not break the streak",0,2'b11,1,3'b000);
            tick($sformatf("Acquisition header %0d",sample),1,sample%2 ? 2'b01 : 2'b10,1,3'b000);
        end
        for (int sample=1; sample<=8; sample=sample+1) begin
            if (sample==4)
                tick("A tracking bubble does not use a window position",0,2'b11,1,3'b100);
            if (sample>=7)
                tick($sformatf("Window one bad sample %0d",sample),1,2'b00,1,3'b100);
            else
                tick($sformatf("Window one legal sample %0d",sample),1,2'b01,1,3'b101);
        end
        for (int sample=1; sample<=8; sample=sample+1) begin
            if (sample==1 || sample==4 || sample==8)
                tick($sformatf("Window two bad sample %0d",sample),1,2'b11,1,3'b100);
            else
                tick($sformatf("Window two legal sample %0d",sample),1,2'b10,1,3'b101);
        end
        tick("Drop lock when the third bad header was the window tail",1,2'b01,0,3'b010);
        tick("A pending resynchronization request cannot deliver blocks",1,2'b01,0,3'b010);
        tick("The SERDES model accepts the second one-bit slip",1,2'b10,1,3'b010);
        tick("The first good header during guard does not count",1,2'b01,1,3'b000);
        tick("The second good header during guard does not count",1,2'b10,1,3'b000);
        for (int sample=1; sample<=8; sample=sample+1)
            tick($sformatf("Reacquisition header %0d",sample),1,2'b01,1,3'b000);
        tick("Deliver the first eligible block after reacquisition",1,2'b10,1,3'b101);
        rst_n=0;
        tick("Reset gates lock and delivery even with a legal header",1,2'b01,1,3'b000);
        rst_n=1;
        tick("A new header after reset starts a new streak",1,2'b01,1,3'b000);
        tick("An idle edge after reset does not deliver",0,2'b10,1,3'b000);
        $display("BASER_BLOCK_LOCK_PASS checks=%0d slips=%0d blocks=%0d",checks,slips,blocks);
        $finish;
    end
endmodule
