module coverage_slot (
    input wire clk, rst_n, in_valid, out_ready,
    input wire [3:0] in_data,
    output wire in_ready, out_valid,
    output reg [3:0] out_data
);
    reg full;

    assign in_ready = !full || out_ready;
    assign out_valid = full;

    always @(posedge clk) begin
        if (!rst_n) begin
            full <= 1'b0;
        end else if (in_ready) begin
            full <= in_valid;
            if (in_valid) out_data <= in_data;
        end
    end
endmodule
