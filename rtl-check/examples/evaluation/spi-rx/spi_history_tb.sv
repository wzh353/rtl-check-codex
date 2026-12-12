`timescale 1ns/1ps
module spi_history_tb;
    reg clk=0,rst_n=0,cs_n=1,sclk_rise=0,mosi=0;
    wire byte_valid; wire [7:0] rx_byte;
    spi_rx dut(.*); always #5 clk=!clk;
    integer used=0,acc=0,last=0,words=0,aborts=0,gaps=0,resets=0,seed,pattern,pos;
    reg [31:0] rng;
    task automatic tick(input bit reset_n,select_n,strobe,d);
        bit expect_valid;
        @(negedge clk);
        {rst_n,cs_n,sclk_rise,mosi}={reset_n,select_n,strobe,d};
        @(posedge clk);
        expect_valid=0;
        if (!rst_n) begin
            if (used!=0) resets=resets+1;
            used=0; acc=0; last=0;
        end else if (cs_n) begin
            if (used!=0) aborts=aborts+1;
            used=0; acc=0;
        end else if (sclk_rise) begin
            acc=acc*2+mosi;
            used=used+1;
            if (used==8) begin last=acc; words=words+1; expect_valid=1; used=0; acc=0; end
        end else gaps=gaps+1;
        #1;
        if (byte_valid!==expect_valid || rx_byte!==last[7:0])
            $fatal(1,"SPI history seed=%0d byte=%0d used=%0d expected=%0d/%h actual=%b/%h",seed,pattern,used,expect_valid,last[7:0],byte_valid,rx_byte);
    endtask
    task automatic send_byte(input [7:0] value);
        integer i,n;
        for(i=7;i>=0;i=i-1) begin
            rng=rng^(rng<<13); rng=rng^(rng>>17); rng=rng^(rng<<5);
            for(n=0;n<rng[1:0];n=n+1) tick(1,0,0,~value[i]);
            tick(1,0,1,value[i]);
        end
    endtask
    initial begin
        if (!$value$plusargs("SPI_SEED=%d",seed)) seed=2027;
        rng=seed ? seed : 1;
        tick(0,1,0,0);
        for(pattern=0;pattern<256;pattern=pattern+1) begin
            for(pos=0;pos<pattern%8;pos=pos+1) tick(1,0,1,pattern[pos]);
            if(pattern[3]) tick(0,0,0,1);
            else tick(1,1,pattern[4],1);
            send_byte(pattern[7:0]); send_byte(~pattern[7:0]);
        end
        tick(1,1,0,0);
        if(words!=512 || aborts!=112 || resets!=112 || !gaps) $fatal(1,"incomplete histories");
        $display("SPI_HISTORY seed=%0d words=%0d aborts=%0d partial_resets=%0d gaps=%0d",seed,words,aborts,resets,gaps);
        $display("HISTORY_PASS"); $finish;
    end
endmodule
