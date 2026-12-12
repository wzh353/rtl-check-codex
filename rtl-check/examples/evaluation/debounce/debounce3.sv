module debounce3(input wire clk, rst_n, enable, sample, output wire level);
    reg stable;
    reg [1:0] streak;

    always @(posedge clk) begin
        if (!rst_n) begin
            stable <= 1'b0;
            streak <= 2'd0;
        end else if (sample == stable) begin
            streak <= 2'd0;
        end else if (streak == 2'd2) begin
            stable <= sample;
            streak <= 2'd0;
        end else begin
            streak <= streak + 1'b1;
        end
    end

    assign level = enable ? stable : sample;
endmodule
