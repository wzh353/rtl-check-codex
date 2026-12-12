module skid_stage (
    input wire clk, rst_n,
    input wire in_valid, in_last,
    input wire [7:0] in_data,
    output wire in_ready,
    input wire out_ready,
    output reg out_valid,
    output wire out_last,
    output wire [7:0] out_data
);
    reg spill_valid;
    reg [8:0] head_word, spill_word;
    assign in_ready = !spill_valid;
    assign out_data = head_word[7:0];
    assign out_last = head_word[8];

    always @(posedge clk) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            spill_valid <= 1'b0;
        end else if (out_valid && out_ready && spill_valid) begin
            out_valid <= 1'b1;
            head_word <= spill_word;
            spill_valid <= 1'b0;
        end else if (!out_valid || out_ready) begin
            out_valid <= in_valid;
            if (in_valid) head_word <= {in_last, in_data};
        end else if (in_valid && in_ready) begin
            spill_valid <= 1'b1;
            spill_word <= {in_last, in_data};
        end
    end
endmodule
