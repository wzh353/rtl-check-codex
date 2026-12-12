module sticky_status (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       request,
    input  wire       clear_pending,
    output wire [1:0] status
);
    reg pending;
    always @(posedge clk) begin
        if (!rst_n)
            pending <= 1'b0;
        else
            pending <= request | (pending & ~clear_pending);
    end
    assign status = {pending, request};
endmodule
