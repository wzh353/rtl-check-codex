`timescale 1ns/1ps
module bank_tb;
    reg clk=0, rd_en;
    reg [7:0] wr_addr, rd_addr;
    reg [15:0] wr_data, expected, defined_bits;
    reg [1:0] wr_mask;
    wire [15:0] rd_data;
    byte_bank dut(.*);
    always #5 clk=~clk;
    integer driven=0, checked=0;
    string scene;

    task automatic transfer(input string name, input reg [7:0] wa, input reg [1:0] mask,
                            input reg [15:0] data, input reg read_enable, input reg [7:0] ra,
                            input reg [15:0] wanted, bits_to_check);
        @(negedge clk);
        scene=name; wr_addr=wa; wr_mask=mask; wr_data=data; rd_en=read_enable; rd_addr=ra;
        expected=wanted; defined_bits=bits_to_check; driven=driven+1;
        @(posedge clk); #1;
        if ((rd_data & defined_bits) !== (expected & defined_bits))
            $fatal(1,"%s expected=%h mask=%h actual=%h",scene,expected,defined_bits,rd_data);
        checked=checked+1;
    endtask

    initial begin
        transfer("Write upper byte",8'h3c,2,16'ha580,0,0,0,0);
        transfer("Read partially initialized word",0,0,0,1,8'h3c,16'ha500,16'hff00);
        transfer("Lower byte collision",8'h3c,1,16'hdead,1,8'h3c,16'ha500,16'hff00);
        transfer("Read merged bytes",0,0,0,1,8'h3c,16'ha5ad,16'hffff);
        transfer("Collision returns previous word",8'h3c,3,16'h1234,1,8'h3c,16'ha5ad,16'hffff);
        transfer("Read replacement word",0,0,0,1,8'h3c,16'h1234,16'hffff);
        transfer("Independent addresses",8'hf3,3,16'h9c5a,1,8'h3c,16'h1234,16'hffff);
        transfer("Read second word",0,0,0,1,8'hf3,16'h9c5a,16'hffff);
        transfer("Disabled read holds output",8'h3c,3,16'hb160,0,8'h3c,16'h9c5a,16'hffff);
        transfer("Zero write mask",8'h3c,0,16'hffff,1,8'h3c,16'hb160,16'hffff);
        #1; $display("BANK_PASS"); $finish;
    end
endmodule
