`timescale 1ns/1ps
module delay_pipe_replay_tb;
    localparam integer STEPS = 4;
    reg clk = 0, rst_n, in_valid;
    reg [3:0] in_data;
    wire out_valid;
    wire [3:0] out_data;
    reg [6*STEPS-1:0] drives;
    reg [5:0] launch, bridge;
    reg [4:0] expected;
    integer step;
    delay_pipe dut (.*);

    initial begin
        if (!$value$plusargs("DRIVES=%b", drives))
            drives = {6'b000000, 6'b111101, 6'b100000, 6'b100000};
        if (drives[6*STEPS-1] !== 1'b0 || (^drives === 1'bx))
            $fatal(1, "DRIVES must start with active reset and contain binary inputs");
        for (step = 1; step <= STEPS; step = step + 1) begin
            {rst_n, in_valid, in_data} = drives[6*(STEPS-step) +: 6];
            expected = 5'd0;
            if (step >= 3) begin
                launch = drives[6*(STEPS-step+2) +: 6];
                bridge = drives[6*(STEPS-step+1) +: 6];
                if (launch[5] && bridge[5])
                    expected = launch[4:0];
            end
            #1;
            $display("PIPE_REPLAY step=%0d rst_n=%b in_valid=%b in_data=%04b out_valid=%b out_data=%04b",
                step, rst_n, in_valid, in_data, out_valid, out_data);
            if (step > 1 && {out_valid, out_data} !== expected)
                $fatal(1, "pipeline step %0d expected valid/data=%05b, got %05b",
                    step, expected, {out_valid, out_data});
            #4 clk = 1;
            #5 clk = 0;
        end
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
