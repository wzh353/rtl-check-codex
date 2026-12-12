`timescale 1ns/1ps
module quad_history_tb;
    reg clk=0, rst, a, b;
    wire signed [7:0] position;
    wire invalid;
    integer history, step_num, expected, old_phase, new_phase, diff, checked_histories=0;
    reg [1:0] ab;
    quadrature dut (.*);
    function integer phase(input reg [1:0] sample);
        case (sample)
            2'b00: phase=0;
            2'b01: phase=1;
            2'b11: phase=2;
            2'b10: phase=3;
        endcase
    endfunction
    task tick;
        #1; clk=1; #1; clk=0;
    endtask
    initial begin
        for (history=0;history<64;history=history+1) begin
            rst=1; {a,b}=0; tick; rst=0; expected=0; old_phase=0;
            for (step_num=0;step_num<3;step_num=step_num+1) begin
                ab=(history >> (2*step_num)) & 3;
                {a,b}=ab; new_phase=phase(ab); diff=(new_phase-old_phase+4)%4;
                if (diff==1) expected=expected+1;
                if (diff==3) expected=expected-1;
                tick;
                if ($signed(position) !== expected || invalid !== (diff==2))
                    $fatal(1,"history=%0d frame=%0d expected=%0d invalid=%b",history,step_num,expected,diff==2);
                old_phase=new_phase;
            end
            checked_histories=checked_histories+1;
        end
        $display("CHECKED_QUADRATURE_HISTORIES %0d",checked_histories);
        $display("QUADRATURE_VALIDATED"); $finish;
    end
endmodule
