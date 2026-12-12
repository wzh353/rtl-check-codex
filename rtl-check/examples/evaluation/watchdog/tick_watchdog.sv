module tick_watchdog #(parameter [2:0] LIMIT = 3'd5) (
    input  wire clk, rst_n,
    input  wire tick, kick,
    output wire expired,
    output reg  [2:0] silence
);
    always @(posedge clk) begin
        if (!rst_n || kick)
            silence <= 3'd0;
        else if (tick && silence != LIMIT)
            silence <= silence + 3'd1;
    end

    assign expired = silence == LIMIT;
endmodule
