module axil_write (
    input wire clk, rst_n,
    input wire awvalid, input wire [3:0] awaddr, output wire awready,
    input wire wvalid, input wire [31:0] wdata, input wire [3:0] wstrb, output wire wready,
    output reg bvalid, output reg [1:0] bresp, input wire bready,
    output reg [31:0] reg0, reg1
);
    reg aw_full, w_full;
    reg [3:0] addr_q, strb_q;
    reg [31:0] data_q;
    wire [3:0] commit_addr = addr_q;
    assign awready = !aw_full;
    assign wready = !w_full;
    integer lane;

    always @(posedge clk) begin
        if (!rst_n) begin
            aw_full <= 0;
            w_full <= 0;
            bvalid <= 0;
            bresp <= 0;
            reg0 <= 0;
            reg1 <= 0;
        end else begin
            if (bvalid && bready) bvalid <= 0;
            if (awvalid && awready) begin
                addr_q <= awaddr;
                aw_full <= 1;
            end
            if (wvalid && wready) begin
                data_q <= wdata;
                strb_q <= wstrb;
                w_full <= 1;
            end
            if (aw_full && w_full && (!bvalid || bready)) begin
                aw_full <= 0;
                w_full <= 0;
                bvalid <= 1;
                bresp <= (commit_addr == 0 || commit_addr == 4) ? 2'b00 : 2'b10;
                for (lane=0; lane<4; lane=lane+1) begin
                    if (strb_q[lane]) begin
                        case (commit_addr)
                            0: reg0[8*lane +: 8] <= data_q[8*lane +: 8];
                            4: reg1[8*lane +: 8] <= data_q[8*lane +: 8];
                            default: ;
                        endcase
                    end
                end
            end
        end
    end
endmodule
