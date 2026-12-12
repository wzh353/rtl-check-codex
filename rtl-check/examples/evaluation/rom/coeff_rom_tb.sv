`timescale 1ns/1ps

module coeff_rom_tb #(parameter integer BANK = 0) ();
    logic clk = 0, rst_n = 0, request = 0;
    logic [2:0] address = 0;
    wire valid, bad_address;
    wire signed [11:0] coefficient;
    coeff_rom #(.BANK(BANK)) dut (.*);
    always #5 clk = ~clk;

    function automatic integer expected_word(input integer index);
        if (BANK == 0) begin
            case (index)
                0: return 7;
                1: return -189;
                2: return 256;
                3: return -2048;
                4: return 2047;
                default: return 0;
            endcase
        end
        case (index)
            0: return 53;
            1: return -2;
            2: return 1056;
            3: return 1;
            4: return -1856;
            default: return 0;
        endcase
    endfunction

    task automatic read_word(input integer index);
        @(negedge clk);
        request = 1;
        address = 3'(index);
        @(posedge clk);
        #1;
        if ({valid, bad_address} !== 2'b10)
            $fatal(1, "legal lookup flags bank=%0d address=%0d valid=%b bad=%b", BANK, index, valid, bad_address);
        if ($signed(coefficient) !== expected_word(index))
            $fatal(1, "coefficient mismatch bank=%0d address=%0d expected=%0d actual=%0d",
                   BANK, index, expected_word(index), $signed(coefficient));
    endtask

    initial begin
        @(negedge clk);
        rst_n = 1;
        for (integer index = 0; index < 5; index++) read_word(index);
        @(negedge clk);
        request = 0;
        address = 0;
        @(posedge clk);
        #1;
        if ({valid, bad_address} !== 2'b00 || $signed(coefficient) !== expected_word(4))
            $fatal(1, "idle lookup must clear flags and hold the coefficient bank=%0d valid=%b bad=%b value=%0d",
                   BANK, valid, bad_address, $signed(coefficient));
        $display("ROM bank=%0d verified_words=5 last=%0d", BANK, $signed(coefficient));
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
