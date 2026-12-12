`timescale 1ns/1ps
module hold_word_tb;
    parameter MODE=0;
    reg clk=0, rst=0;
    reg out_valid=0, out_ready=0, out_last=0;
    reg [1:0] out_keep=0, expected_keep=0;
    reg [15:0] offered=0;
    wire [15:0] out_data;
    reg drove=0, checked=0;
    reg [7:0] expected_transfer=8'hA1;
    integer transfers=0;

    hold_word dut(.*);
    always #5 clk=~clk;

    always @(posedge clk) begin
        if (out_valid !== 1'b1 || out_keep !== expected_keep)
            $fatal(1,"Control sample differs from the test scenario");
        checked=~checked;
        if (out_valid && out_ready && !rst) begin
            if (out_keep[0] && out_data[7:0] !== expected_transfer)
                $fatal(1,"Unexpected accepted byte");
            transfers=transfers+1;
            if (MODE==7) offered <= 16'h79AF;
        end
    end

    initial begin
        #2;
        out_valid=1;
        out_last=1;
        out_keep=MODE==6 ? 2'b00 : 2'b01;
        expected_keep=out_keep;
        offered=16'hD1A1;
        drove=~drove;
        #10;
        offered={8'b10xz0011,8'hA1};
        case (MODE)
            1: offered[7:0]=8'hA0;
            2: begin out_keep=2'b11; expected_keep=2'b11; end
            3: begin out_keep=2'bz1; expected_keep=2'bz1; end
            4: offered[0]=1'bx;
            6: out_last=0;
            8: begin rst=1; out_keep=2'bxx; expected_keep=2'bxx; end
            9: offered[1:0]=2'b1x;
            10: begin out_keep=2'bx0; expected_keep=2'bx0; end
            default: ;
        endcase
        drove=~drove;
        #10;
        rst=0;
        out_ready=1;
        out_last=1;
        out_keep=MODE==6 ? 2'b00 : 2'b01;
        expected_keep=out_keep;
        expected_transfer=MODE==5 ? 8'hA0 : 8'hA1;
        offered={8'hE2,expected_transfer};
        drove=~drove;
        #5;
        if (transfers!=1) $fatal(1,"Wrong transfer count");
        $display("HOLD_WORD_PASS");
        $finish;
    end
endmodule
