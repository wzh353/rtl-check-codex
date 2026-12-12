module coeff_rom #(
    parameter integer BANK = 0
) (
    input  logic clk, rst_n,
    input  logic request,
    input  logic [2:0] address,
    output logic valid, bad_address,
    output logic signed [11:0] coefficient
);
    localparam integer ENTRIES = 5;
    logic [11:0] words [0:ENTRIES-1];

    generate
        if (BANK == 0) begin : nominal_bank
            initial $readmemh("tables/cal_nominal.hex", words);
        end else begin : alternate_bank
            initial $readmemh("tables/cal alt.hex", words);
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            valid <= 1'b0;
            bad_address <= 1'b0;
            coefficient <= '0;
        end else begin
            valid <= request;
            bad_address <= request && address >= ENTRIES;
            if (request) coefficient <= address < ENTRIES ? words[address] : '0;
        end
    end
endmodule
