module stream_queue #(
    parameter integer DEPTH = 4,
    parameter integer DATA_WIDTH = 8,
    localparam integer PTR_WIDTH = DEPTH > 1 ? $clog2(DEPTH) : 1,
    localparam integer COUNT_WIDTH = $clog2(DEPTH + 1)
) (
    input  logic                  clk, rst_n,
    input  logic                  in_valid,
    output logic                  in_ready,
    input  logic [DATA_WIDTH-1:0] in_data,
    input  logic                  in_last,
    output logic                  out_valid,
    input  logic                  out_ready,
    output logic [DATA_WIDTH-1:0] out_data,
    output logic                  out_last
);
    logic [DATA_WIDTH:0] slots [0:DEPTH-1];
    logic [PTR_WIDTH-1:0] read_ptr, write_ptr;
    logic [COUNT_WIDTH-1:0] used;
    wire push = in_valid && in_ready;
    wire pop = out_valid && out_ready;

    assign out_valid = used != '0;
    assign in_ready = (used < COUNT_WIDTH'(DEPTH)) || pop;
    assign {out_last, out_data} = slots[read_ptr];

    function automatic [PTR_WIDTH-1:0] advance(input logic [PTR_WIDTH-1:0] address);
        return address == PTR_WIDTH'(DEPTH - 1) ? '0 : address + 1'b1;
    endfunction

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            read_ptr <= '0;
            write_ptr <= '0;
            used <= '0;
        end else begin
            if (pop) read_ptr <= advance(read_ptr);
            if (push) begin
                slots[write_ptr] <= {in_last, in_data};
                write_ptr <= advance(write_ptr);
            end
            case ({push, pop})
                2'b10: used <= used + 1'b1;
                2'b01: used <= used - 1'b1;
                default: used <= used;
            endcase
        end
    end
endmodule
