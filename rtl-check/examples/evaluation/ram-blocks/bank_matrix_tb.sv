`timescale 1ns/1ps
module bank_matrix_tb;
    reg clk=0, rd_en=0;
    reg [7:0] wr_addr=0,rd_addr=0;
    reg [15:0] wr_data=0;
    reg [1:0] wr_mask=0;
    wire [15:0] rd_data;
    byte_bank dut(.*);
    always #5 clk=~clk;
    reg [7:0] high_byte [0:255], low_byte [0:255];
    reg [15:0] previous;
    reg valid=0;
    integer checks=0, a, m;
    task automatic cycle(input reg [7:0] wa, input reg [1:0] mask, input reg [15:0] data,
                         input reg read_enable, input reg [7:0] ra);
        @(negedge clk);
        wr_addr=wa; wr_mask=mask; wr_data=data; rd_en=read_enable; rd_addr=ra;
        if(read_enable) begin previous={high_byte[ra],low_byte[ra]}; valid=1; end
        @(posedge clk); #1;
        if(valid) begin
            if(rd_data !== previous) $fatal(1,"wa=%h mask=%b read=%b ra=%h expected=%h actual=%h",wa,mask,read_enable,ra,previous,rd_data);
            checks=checks+1;
        end
        if(mask[1]) high_byte[wa]=data[15:8];
        if(mask[0]) low_byte[wa]=data[7:0];
    endtask
    initial begin
        for(a=0;a<256;a=a+1) cycle(a,3,{a[7:0],~a[7:0]},0,0);
        for(a=0;a<256;a=a+1)
            for(m=0;m<4;m=m+1) begin
                cycle(a,m,~{high_byte[a],low_byte[a]},1,a);
                cycle(a,m,{a[7:0]^8'ha6,a[7:0]^8'h53},1,a[7:0]^8'h81);
                cycle(a,m,{a[7:0]^8'h45,a[7:0]^8'hba},0,a);
                cycle(a,0,0,1,a);
            end
        for(a=0;a<256;a=a+1) cycle(0,0,0,1,a);
        $display("BANK_MATRIX addresses=256 masks=4 checks=%0d",checks);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
