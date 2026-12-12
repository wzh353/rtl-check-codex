`timescale 1ns/1ps
module quadrature_tb;
    reg clk = 0, rst = 1, a = 0, b = 0;
    wire signed [7:0] position;
    wire invalid;
    reg signed [7:0] expected;
    reg expected_invalid;
    string scene;
    event phase_driven, checked;
    quadrature dut (.*);

    task automatic drive_a(input bit level);
        a = level;
        -> phase_driven;
        #0;
    endtask
    task automatic drive_b(input bit level);
        b = level;
        -> phase_driven;
        #0;
    endtask
    task automatic check_step(input integer count, input bit fault, input string label_text);
        #2; clk = 1;
        #1; expected = count; expected_invalid = fault; scene = label_text;
        -> checked;
        if (position !== expected || invalid !== expected_invalid)
            $fatal(1, "%s state=%b%b expected=%0d/%b actual=%0d/%b", scene, a, b, expected, expected_invalid, position, invalid);
        #1; clk = 0;
    endtask
    initial begin
        #1; clk = 1; #1; clk = 0; rst = 0;
        #8;
        drive_b(1); check_step(1, 0, "Forward B rise");
        drive_a(1); check_step(2, 0, "Forward A rise");
        drive_b(0); check_step(3, 0, "Forward B fall");
        drive_a(0); check_step(4, 0, "Forward A fall");
        drive_a(1); check_step(3, 0, "Reverse A rise");
        drive_a(0); drive_b(1); check_step(3, 1, "Two-pin jump");
        drive_b(0); check_step(2, 0, "Reverse after jump");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
