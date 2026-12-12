`timescale 1ns/1ps
module axi_read_id_scheduler #(
    parameter int ID_WIDTH = 2,
    parameter int DEPTH = 4
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                arvalid,
    output logic                arready,
    input  logic [ID_WIDTH-1:0] arid,
    input  logic [31:0]         araddr,
    input  logic [7:0]          arlen,
    input  logic [2:0]          arsize,
    output logic                rvalid,
    input  logic                rready,
    output logic [ID_WIDTH-1:0] rid,
    output logic [31:0]         rdata,
    output logic [1:0]          rresp,
    output logic                rlast
);
    localparam int COUNT_WIDTH = $clog2(DEPTH+1);
    logic [ID_WIDTH-1:0] ids [0:DEPTH-1];
    logic [31:0] addresses [0:DEPTH-1];
    logic [8:0] remaining [0:DEPTH-1];
    logic [2:0] sizes [0:DEPTH-1];
    logic [COUNT_WIDTH-1:0] count;
    logic [ID_WIDTH-1:0] last_id;
    logic [ID_WIDTH-1:0] next_id;
    logic valid_q;
    logic accept_ar, advance_r, offer, retire;
    integer selected, append_slot;

    function automatic logic [31:0] next_address(input logic [31:0] address, input logic [2:0] size);
        logic [31:0] step;
        step = 32'd1 << size;
        next_address = (address & ~(step-1)) + step;
    endfunction

    assign arready = rst_n && count < DEPTH;
    assign rvalid = rst_n && valid_q;
    assign accept_ar = arvalid && arready;
    assign advance_r = !valid_q || rready;
    assign next_id = last_id + 1'b1;
    assign offer = advance_r && selected >= 0;
    assign retire = offer && remaining[selected] == 9'd1;
    assign append_slot = int'(count) - int'(retire);

    always_comb begin : choose_read
        integer choice;
        choice = -1;
        for (integer slot=0; slot<DEPTH; slot=slot+1) begin
            if (slot < count) begin
                if (choice < 0)
                    choice = slot;
                else if (ID_WIDTH'(ids[slot]-next_id) < ID_WIDTH'(ids[choice]-next_id))
                    choice = slot;
            end
        end
        selected = choice;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            count <= 0;
            last_id <= '1;
            valid_q <= 0;
            rid <= 0;
            rdata <= 0;
            rresp <= 0;
            rlast <= 0;
        end else begin
            count <= count + accept_ar - retire;
            if (advance_r)
                valid_q <= offer;
            if (offer) begin
                rid <= ids[selected];
                last_id <= ids[selected];
                rdata <= {addresses[selected][31:2],2'b00} ^ 32'hc39e5a17;
                rresp <= addresses[selected][5:4];
                rlast <= retire;
                if (retire) begin
                    for (integer slot=0; slot<DEPTH-1; slot=slot+1) begin
                        if (slot >= selected) begin
                            ids[slot] <= ids[slot+1];
                            addresses[slot] <= addresses[slot+1];
                            remaining[slot] <= remaining[slot+1];
                            sizes[slot] <= sizes[slot+1];
                        end
                    end
                end else begin
                    addresses[selected] <= next_address(addresses[selected],sizes[selected]);
                    remaining[selected] <= remaining[selected] - 9'd1;
                end
            end
            if (accept_ar) begin
                ids[append_slot] <= arid;
                addresses[append_slot] <= araddr;
                remaining[append_slot] <= {1'b0,arlen} + 9'd1;
                sizes[append_slot] <= arsize;
            end
        end
    end
endmodule
