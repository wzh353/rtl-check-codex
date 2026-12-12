`timescale 1ns/1ps
module byte_lane_matrix_tb;
    reg [4095:0] data;
    reg [511:0] strobes;
    reg [8:0] sel;
    reg enable;
    wire [7:0] byte_out;
    wire strobe_out;
    byte_lane dut(.*);
    integer lane, value, bit_no, mark, checked;
    reg [7:0] wanted;
    task automatic verify(input reg [7:0] byte_expected, input reg strobe_expected);
        begin
            #1;
            if ({byte_out,strobe_out} !== {byte_expected,strobe_expected})
                $fatal(1,"lane=%0d enable=%b expected=%h:%b actual=%h:%b",sel,enable,byte_expected,strobe_expected,byte_out,strobe_out);
        end
    endtask
    initial begin
        data=0; strobes=0; checked=0;
        for (lane=0;lane<512;lane=lane+1) begin
            sel=lane;
            for (value=0;value<256;value=value+1) begin
                wanted=value;
                for (bit_no=0;bit_no<8;bit_no=bit_no+1) begin
                    data[8*lane+bit_no]=wanted[bit_no];
                    data[8*(lane^256)+bit_no]=!wanted[bit_no];
                end
                for (mark=0;mark<2;mark=mark+1) begin
                    strobes[lane]=mark[0]; strobes[lane^1]=!mark[0];
                    enable=1; verify(wanted,mark[0]);
                    enable=0; verify(8'h00,1'b0);
                    checked=checked+2;
                end
            end
        end
        if (checked!=524288) $fatal(1,"Incomplete lane matrix");
        $display("BYTE_LANE_MATRIX lanes=512 byte_values=256 vectors=%0d",checked);
        // A selected X or Z stays in that bit only. A known disable masks it.
        data=0; sel=9'd511; data[4095:4088]=8'b10xz01zx; strobes[511]=1'bz;
        enable=1; verify(8'b10xz01zx,1'bx);
        enable=0; verify(0,0);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
