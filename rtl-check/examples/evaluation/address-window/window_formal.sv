module window_formal #(
    parameter integer AW = 4,
    parameter [AW-1:0] BASE = 4,
    parameter integer WORDS = 3
) (
    input wire [AW-1:0] addr,
    output wire hit,
    output wire [AW-1:0] offset
);
    address_window #(.AW(AW), .BASE(BASE), .WORDS(WORDS)) dut(.*);
    wire [AW:0] address = {1'b0, addr};
    wire [AW:0] first = {1'b0, BASE};
    wire [AW:0] limit = first + WORDS;
    wire selected = address >= first && address < limit;
    always @* begin
        decode: assert (hit == selected);
        mapped_address: assert (selected ? first + {1'b0, offset} == address : offset == 0);
        inside_window: cover (selected);
        outside_window: cover (!selected);
    end
endmodule
