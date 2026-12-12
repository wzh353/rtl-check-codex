`timescale 1ns/1ps

module counter (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       en,
    output logic [7:0] count
);
    wire [7:0] next_count;
`ifdef FPGA_SPLIT_CARRY
    assign next_count[3:0] = count[3:0] + 4'd1;
    wire carry = count[3:0] == 4'hf;
    assign next_count[7:4] = count[7:4] + {3'b0, carry};
`else
    assign next_count = count + 8'd1;
`endif

    always_ff @(posedge clk) begin
        if (!rst_n)
            count <= 8'd0;
        else if (en)
            count <= next_count;
    end
endmodule
