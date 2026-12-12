module serial_match (
    input wire clk,
    input wire rst_n,
    input wire sample_en,
    input wire serial_in,
    output wire matched
);
    reg [3:0] history;
    reg [2:0] filled;

    always @(posedge clk) begin
        if (!rst_n) begin
            history <= 4'b0000;
            filled <= 3'd0;
        end else if (sample_en) begin
            history <= {history[2:0], serial_in};
            if (filled < 3'd4)
                filled <= filled + 3'd1;
        end
    end

    assign matched = rst_n && filled == 3'd4 && history == 4'b1011;
endmodule
