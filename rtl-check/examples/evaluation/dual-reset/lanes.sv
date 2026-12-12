module lanes (
    input wire clk, rst_n, aux_reset, enable, data,
    output reg left_pin, right_pin
);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) left_pin <= 1'b0;
        else if (enable) left_pin <= data;
    end

    always @(posedge clk or posedge aux_reset) begin
        if (aux_reset) right_pin <= 1'b1;
        else if (enable) right_pin <= data;
    end
endmodule
