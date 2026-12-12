`timescale 1ns/1ps
module gray_cycle_tb;
    reg wclk=0, rclk=0, rst_n=1, advance=0;
    wire [2:0] launched, observed;
    gray_ptr dut(.*);
    function automatic [2:0] binary_of(input [2:0] gray);
        binary_of={gray[2],^gray[2:1],^gray};
    endfunction
    reg [2:0] expected=0;
    reg [2:0] prior;
    integer i;
    task automatic src(input bit step);
        prior=launched; advance=step; #1; wclk=1; #1;
        if(step) expected=expected+3'd1;
        if(binary_of(launched)!==expected)
            $fatal(1,"gray cycle want=%0d decoded=%0d prior=%03b launched=%03b",expected,binary_of(launched),prior,launched);
        if(!step && launched!==prior) $fatal(1,"source advanced with enable low");
        wclk=0;
    endtask
    initial begin
        #1; rst_n=0; #1; rst_n=1;
        for(i=0;i<8;i=i+1) begin src(1); src(0); end
        $display("PUBLIC_GRAY_SEQUENCE 8 ADVANCES 8 HOLDS");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
