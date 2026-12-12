`timescale 1ns/1ps
module fifo_flag_wave_tb;
    reg wclk=0, rclk=0, rst_n=1, wreq=0, rreq=0;
    reg [7:0] wdata=0;
    wire wfull, rempty;
    wire [7:0] rdata;
    reg expected_flag;
    integer edge_number;
    event driving, checking_empty, checking_full;
    async_fifo4 dut(.*);

    task automatic write_word(input [7:0] word);
        wreq=1; wdata=word;
        #1; wclk=1; #1; wclk=0; #1;
    endtask

    task automatic check_read_side(input bit expected, input integer n);
        wreq=0; rreq=0;
        -> driving;
        #1; rclk=1; #1;
        expected_flag=expected; edge_number=n;
        -> checking_empty;
        if (rempty !== expected_flag)
            $fatal(1,"read side edge=%0d expected empty=%b got=%b",n,expected_flag,rempty);
        rclk=0; #1;
    endtask

    task automatic check_write_side(input bit expected, input integer n);
        wreq=0; rreq=0;
        -> driving;
        #1; wclk=1; #1;
        expected_flag=expected; edge_number=n;
        -> checking_full;
        if (wfull !== expected_flag)
            $fatal(1,"write side edge=%0d expected full=%b got=%b",n,expected_flag,wfull);
        wclk=0; #1;
    endtask

    initial begin
        #1; rst_n=0; #1; rst_n=1;
        write_word(8'h71); write_word(8'h72); write_word(8'h73); write_word(8'h74);
        if(wfull !== 1) $fatal(1,"test requires a filled FIFO");
        check_read_side(1,1); check_read_side(1,2); check_read_side(0,3);
        rreq=1;
        #1; rclk=1; #1;
        if(rdata !== 8'h71) $fatal(1,"the first read must free one slot");
        rclk=0; #1;
        check_write_side(1,1); check_write_side(1,2); check_write_side(0,3);
        $display("FIFO_FLAG_WAVE_PASS"); $finish;
    end
endmodule
