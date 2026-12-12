module quadrature(input wire clk, rst, a, b, output reg signed [7:0] position, output reg invalid);
    reg [1:0] previous;
    wire [1:0] current = {a, b};
    always @(posedge clk) begin
        previous <= current;
        invalid <= 1'b0;
        if (rst) begin
            previous <= 0;
            position <= 0;
        end else begin
            case ({previous, current})
                4'b0001, 4'b0111, 4'b1110, 4'b1000: position <= position + 1'b1;
                4'b0010, 4'b1011, 4'b1101, 4'b0100: position <= position - 1'b1;
                default: invalid <= (previous ^ current) == 2'b11;
            endcase
        end
    end
endmodule
