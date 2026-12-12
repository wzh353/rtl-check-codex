module split_tb;
    reg clk=0, arst=0;
    reg [1:0] data=0;
    wire [1:0] capture;
    split dut(.*);
    task automatic sample(input [1:0] want);
        #1;
        if (capture !== want) $fatal(1,"got %b, expected %b",capture,want);
    endtask
    task automatic cycle(input [1:0] word, input [1:0] want);
        data=word;
        #9; clk=1; #10; clk=0;
        sample(want);
    endtask
    initial begin
        #1; arst=1; sample(2'b10);
        arst=0;
        cycle(0,2);
        cycle(1,2);
        cycle(3,3);
        cycle(0,0);
        arst=1; sample(2'b10);
        $display("NESTED_PASS");
        $finish;
    end
endmodule
