`timescale 1ns/1ps
module priority_select_tb;
    reg [3:0] requests = 0;
    wire valid;
    wire [1:0] index;
    reg [2:0] expected;
    string scene;
    event drove, checked;
    priority_select dut (.*);

    task automatic apply(input [3:0] mask, input [2:0] result, input string label_text);
        requests = mask;
        -> drove;
        #0;
        expected = result;
        scene = label_text;
        -> checked;
        if ({valid, index} !== expected)
            $fatal(1, "mask=%b expected=%b actual=%b", requests, expected, {valid, index});
        #0;
    endtask

    initial begin
        #10;
        apply(4'b0010, 3'b101, "Only bit one");
        apply(4'b1010, 3'b101, "Bit one has priority over three");
        apply(4'b1000, 3'b111, "Withdraw bit one");
        #10;
        apply(4'b0000, 3'b000, "No request");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
