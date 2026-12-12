module mask_count #(parameter integer WIDTH = 16) (
    input wire [WIDTH-1:0] mask,
    output wire [$clog2(WIDTH+1)-1:0] count,
    output wire empty,
    output wire one_hot
);
    reg [$clog2(WIDTH+1)-1:0] total;
    integer lane;
    always @* begin
        total = 0;
        for (lane = 0; lane < WIDTH; lane = lane + 1)
            total = total + mask[lane];
    end
    assign count = total;
    assign empty = (mask == 0);
    assign one_hot = (total == 1);
endmodule
