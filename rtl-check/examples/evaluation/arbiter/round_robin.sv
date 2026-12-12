module round_robin #(
    parameter integer PORTS = 4
) (
    input  logic             clk,
    input  logic             rst_n,
    input  logic [PORTS-1:0] request,
    input  logic             take,
    output logic [PORTS-1:0] grant
);
    localparam integer INDEX_WIDTH = PORTS > 1 ? $clog2(PORTS) : 1;
    logic [INDEX_WIDTH-1:0] cursor, winner, locked_index;
    logic locked;

    always_comb begin : select_winner
        integer slot;
        logic found;
        grant = '0;
        winner = cursor;
        found = 0;
        slot = 0;

        if (locked) begin
            winner = locked_index;
            grant[locked_index] = request[locked_index];
        end else begin
            for (integer offset = 0; offset < PORTS; offset = offset + 1) begin
                slot = int'(cursor) + offset;
                if (slot >= PORTS) slot = slot - PORTS;
                if (!found && request[slot]) begin
                    grant[slot] = 1'b1;
                    winner = INDEX_WIDTH'(slot);
                    found = 1;
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            cursor       <= '0;
            locked       <= 1'b0;
            locked_index <= '0;
        end else if (take && (|grant)) begin
            cursor <= winner == INDEX_WIDTH'(PORTS-1) ? '0 : winner + 1'b1;
            locked <= 1'b0;
        end else if (!locked && (|grant)) begin
            locked       <= 1'b1;
            locked_index <= winner;
        end
    end
endmodule
