module port_pipe(input wire clk, rst_n, input wire [3:0] d, output wire [3:0] tx);
    reg [3:0] sent;
    wire [3:0] mixed = d + {d[2:0], 1'b0};
    always @(posedge clk) begin
        if (!rst_n) sent <= 0;
        else sent <= mixed;
    end
    assign tx = sent;
endmodule
