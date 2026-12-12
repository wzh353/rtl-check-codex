`timescale 1ns/1ps
module axi_write_id_scheduler #(
    parameter int ID_WIDTH = 2,
    parameter int DEPTH = 4
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                awvalid,
    output logic                awready,
    input  logic [ID_WIDTH-1:0] awid,
    input  logic [1:0]          awresp,
    input  logic                wvalid,
    output logic                wready,
    input  logic                wlast,
    output logic                bvalid,
    input  logic                bready,
    output logic [ID_WIDTH-1:0] bid,
    output logic [1:0]          bresp
);
    localparam int COUNT_WIDTH = $clog2(DEPTH+1);
    logic [ID_WIDTH-1:0] ids [0:DEPTH-1];
    logic [1:0] responses [0:DEPTH-1];
    logic [COUNT_WIDTH-1:0] address_count, paired_count, early_packets;
    logic bvalid_q;
    logic accept_aw, end_packet, pair_packet, advance_b, move_to_b;
    integer selected, append_slot;

    assign awready = rst_n && address_count < DEPTH;
    assign wready = rst_n && early_packets < DEPTH;
    assign bvalid = rst_n && bvalid_q;
    assign accept_aw = awvalid && awready;
    assign end_packet = wvalid && wready && wlast;
    assign pair_packet = (early_packets != 0 || end_packet)
        && (address_count > paired_count || accept_aw);
    assign advance_b = !bvalid_q || bready;
    assign move_to_b = advance_b && selected >= 0;
    assign append_slot = int'(address_count) - int'(move_to_b);

    always_comb begin : choose_response
        integer choice;
        choice = -1;
        for (integer slot = 0; slot < DEPTH; slot = slot+1) begin
            if (slot < paired_count) begin
                if (choice < 0)
                    choice = slot;
                else if (ids[slot] < ids[choice])
                    choice = slot;
            end
        end
        selected = choice;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            address_count <= 0;
            paired_count <= 0;
            early_packets <= 0;
            bvalid_q <= 0;
            bid <= 0;
            bresp <= 0;
        end else begin
            address_count <= address_count + accept_aw - move_to_b;
            paired_count <= paired_count + pair_packet - move_to_b;
            early_packets <= early_packets + end_packet - pair_packet;
            if (advance_b)
                bvalid_q <= move_to_b;
            if (move_to_b) begin
                bid <= ids[selected];
                bresp <= responses[selected];
                for (integer slot = 0; slot < DEPTH-1; slot = slot+1) begin
                    if (slot >= selected) begin
                        ids[slot] <= ids[slot+1];
                        responses[slot] <= responses[slot+1];
                    end
                end
            end
            if (accept_aw) begin
                ids[append_slot] <= awid;
                responses[append_slot] <= awresp;
            end
        end
    end
endmodule
