module cdc_mailbox (
    input  logic       src_clk,
    input  logic       src_rst_n,
    input  logic       src_valid,
    output wire        src_ready,
    input  logic [7:0] src_data,
    input  logic       dst_clk,
    input  logic       dst_rst_n,
    output logic       dst_valid,
    input  logic       dst_ready,
    output logic [7:0] dst_data
);
    logic request_toggle, acknowledge_toggle;
    logic [7:0] held_data;
    (* ASYNC_REG = "TRUE" *) logic acknowledge_meta, acknowledge_seen;
    (* ASYNC_REG = "TRUE" *) logic request_meta, request_seen;

    assign src_ready = request_toggle == acknowledge_seen;

    always_ff @(posedge src_clk) begin
        if (!src_rst_n) begin
            request_toggle   <= 1'b0;
            held_data        <= '0;
            acknowledge_meta <= 1'b0;
            acknowledge_seen <= 1'b0;
        end else begin
            acknowledge_meta <= acknowledge_toggle;
            acknowledge_seen <= acknowledge_meta;
            if (src_valid && src_ready) begin
                held_data      <= src_data;
                request_toggle <= !request_toggle;
            end
        end
    end

    always_ff @(posedge dst_clk) begin
        if (!dst_rst_n) begin
            request_meta       <= 1'b0;
            request_seen       <= 1'b0;
            acknowledge_toggle <= 1'b0;
            dst_valid          <= 1'b0;
            dst_data           <= '0;
        end else begin
            request_meta <= request_toggle;
            request_seen <= request_meta;
            if (dst_valid && dst_ready) begin
                dst_valid          <= 1'b0;
                acknowledge_toggle <= request_seen;
            end else if (!dst_valid && request_seen != acknowledge_toggle) begin
                dst_data  <= held_data;
                dst_valid <= 1'b1;
            end
        end
    end
endmodule
