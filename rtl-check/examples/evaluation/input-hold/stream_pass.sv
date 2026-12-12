module stream_pass (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       in_valid,
    input  wire [3:0] in_data,
    input  wire       in_last,
    input  wire       out_ready,
    output wire       in_ready,
    output wire       out_valid,
    output wire [3:0] out_data,
    output wire       out_last
);
    reg stalled;
    reg [3:0] held_data;
    reg held_last;

    always @(posedge clk) begin
        if (!rst_n) begin
            stalled <= 1'b0;
        end else begin
            stalled <= in_valid && !in_ready;
            held_data <= in_data;
            held_last <= in_last;
        end
    end

    assign in_ready = out_ready;
    assign out_valid = rst_n && in_valid;
    assign out_data = stalled ? held_data : in_data;
    assign out_last = stalled ? held_last : in_last;
endmodule

