`timescale 1ns/1ps
module quad_four_state_tb;
    reg clk=0, rst, a, b;
    wire signed [7:0] position;
    wire invalid;
    quadrature dut (.*);
    integer i, j, expected_position, checked_pairs=0, ambiguous=0;
    reg [1:0] first, second;
    reg expected_invalid;

    function automatic reg symbol(input integer n);
        case (n & 3)
            0: symbol=1'b0;
            1: symbol=1'b1;
            2: symbol=1'bx;
            3: symbol=1'bz;
        endcase
    endfunction
    function automatic bit compatible(input reg [1:0] observed, input reg [1:0] known);
        integer k;
        begin
            compatible=1;
            for (k=0;k<2;k=k+1)
                if ((observed[k] === 1'b0 && known[k]) || (observed[k] === 1'b1 && !known[k]))
                    compatible=0;
        end
    endfunction
    // Resolve unknown pin values both ways and classify every compatible transition.
    function automatic reg invalid_oracle(input reg [1:0] prev_phase, next_phase);
        integer old_bits, new_bits;
        bit possible_diagonal, possible_legal;
        begin
            possible_diagonal=0; possible_legal=0;
            for (old_bits=0;old_bits<4;old_bits=old_bits+1)
                for (new_bits=0;new_bits<4;new_bits=new_bits+1)
                    if (compatible(prev_phase,old_bits[1:0]) && compatible(next_phase,new_bits[1:0])) begin
                        if ((old_bits ^ new_bits) == 3) possible_diagonal=1;
                        else possible_legal=1;
                    end
            invalid_oracle=possible_diagonal && possible_legal ? 1'bx : possible_diagonal;
        end
    endfunction
    function automatic integer rank_phase(input reg [1:0] phase);
        case (phase)
            0: rank_phase=0;
            1: rank_phase=1;
            3: rank_phase=2;
            2: rank_phase=3;
            default: rank_phase=-1;
        endcase
    endfunction
    function automatic integer movement(input reg [1:0] prev_phase, next_phase);
        integer old_rank, new_rank, distance;
        begin
            old_rank=rank_phase(prev_phase); new_rank=rank_phase(next_phase);
            distance=(new_rank-old_rank+4)%4;
            movement=0;
            if (old_rank>=0 && new_rank>=0) begin
                if (distance==1) movement=1;
                if (distance==3) movement=-1;
            end
        end
    endfunction
    task tick;
        #1; clk=1; #1; clk=0;
    endtask
    initial begin
        for (i=0;i<16;i=i+1) for (j=0;j<16;j=j+1) begin
            rst=1; {a,b}=0; tick; rst=0;
            first={symbol(i>>2),symbol(i)}; second={symbol(j>>2),symbol(j)};
            {a,b}=first; tick;
            {a,b}=second; tick;
            expected_position=movement(2'b00,first)+movement(first,second);
            expected_invalid=invalid_oracle(first,second);
            if ($signed(position) !== expected_position || invalid !== expected_invalid)
                $fatal(1,"four-state pair %b->%b expected=%0d/%b actual=%0d/%b",first,second,expected_position,expected_invalid,position,invalid);
            checked_pairs=checked_pairs+1;
            if (expected_invalid === 1'bx) ambiguous=ambiguous+1;
        end
        if (checked_pairs!=256 || ambiguous!=192) $fatal(1,"incomplete four-state oracle");
        $display("CHECKED_FOUR_STATE_PAIRS %0d AMBIGUOUS %0d",checked_pairs,ambiguous);
        $display("FOUR_STATE_PASS"); $finish;
    end
endmodule
