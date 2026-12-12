module address_window #(
    parameter integer AW = 4,
    parameter [AW-1:0] BASE = 4,
    parameter integer WORDS = 3
) (
    input  wire [AW-1:0] addr,
    output wire          hit,
    output wire [AW-1:0] offset
);
    wire [AW-1:0] delta = addr - BASE;
    assign hit = addr >= BASE && {1'b0, delta} < WORDS;
    assign offset = hit ? delta : {AW{1'b0}};
endmodule
