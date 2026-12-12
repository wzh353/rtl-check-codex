module reset_release(input wire clk, arst_n, output reg released);
    reg first_stage;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            first_stage <= 1'b0;
            released <= 1'b0;
        end else begin
            first_stage <= 1'b1;
            released <= first_stage;
        end
    end
endmodule
