module axi_burst_formal (
    input wire clk, rst_n, req_valid, arready,
    input wire [31:0] req_addr,
    input wire [15:0] req_bytes,
    output wire req_ready, req_rejected, arvalid,
    output wire [31:0] araddr,
    output wire [7:0] arlen,
    output wire [2:0] arsize,
    output wire [1:0] arburst,
    output wire [12:0] ar_payload_bytes
);
    axi_read_burst_splitter dut(.*);

    wire [32:0] request_end = {1'b0, req_addr} + {17'd0, req_bytes};
    wire rejected = request_end > 33'h100000000;
    wire [32:0] aligned_addr = {1'b0, araddr[31:2], 2'b00};
    wire [32:0] bus_end = aligned_addr + (({25'd0, arlen} + 33'd1) << 2);
    wire [32:0] bus_last = bus_end - 33'd1;
    wire [32:0] payload_end = {1'b0, araddr} + {20'd0, ar_payload_bytes};

    reg seen = 0, pending, stalled, tail_sent;
    reg [32:0] cursor, wanted_end;
    reg [57:0] held_offer;
    wire [57:0] offered_values = {araddr, arlen, arsize, arburst, ar_payload_bytes};

    always @(posedge clk) begin
        seen <= 1;
        stalled <= rst_n && arvalid && !arready;
        held_offer <= offered_values;
        tail_sent <= rst_n && arvalid && arready && araddr == 32'h00000ffd &&
                     ar_payload_bytes == 13'd3 && payload_end < wanted_end;
        if (!rst_n) begin
            pending <= 0;
            cursor <= 0;
            wanted_end <= 0;
        end else if (req_valid && req_ready) begin
            pending <= !rejected && req_bytes != 0;
            cursor <= {1'b0, req_addr};
            wanted_end <= request_end;
        end else if (arvalid && arready) begin
            cursor <= payload_end;
            pending <= payload_end < wanted_end;
        end
    end

    always @* begin
        if (!seen) assume (!rst_n);
        if (!rst_n) reset_quiet: assert (!arvalid && !req_ready);
        if (seen && rst_n) begin
            tracks_request: assert (arvalid == pending && req_ready == !pending);
            rejects_wrap: assert (req_rejected == (req_valid && req_ready && rejected));
            if (stalled) holds_address: assert (arvalid && offered_values == held_offer);
            if (arvalid) begin
                contiguous_payload: assert ({1'b0, araddr} == cursor && ar_payload_bytes != 0 &&
                                            payload_end <= wanted_end);
                fixed_incr_size: assert (arsize == 3'd2 && arburst == 2'b01);
                stays_in_page: assert (bus_last[32:12] == {1'b0, araddr[31:12]});
                covers_payload: assert (payload_end <= bus_end);
                if (arlen != 0) uses_last_beat: assert (payload_end > bus_end - 33'd4);
                if (payload_end < wanted_end)
                    uses_available_room: assert (arlen == 8'd255 || payload_end[11:0] == 0);
            end
            reaches_next_page: cover (tail_sent && arvalid && arready && araddr == 32'h00001000);
            max_incr: cover (arvalid && arready && arlen == 8'd255);
            unblocks_held_address: cover (stalled && arvalid && arready);
        end
    end
endmodule
