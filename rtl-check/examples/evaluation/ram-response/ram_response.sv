`timescale 1ns/1ps
module ram_response #(
    parameter integer ADDR_WIDTH=9,
    parameter integer DATA_WIDTH=16,
    parameter integer TAG_WIDTH=4
) (
    input  logic                  clk,rst_n,
    input  logic                  wr_en,
    input  logic [ADDR_WIDTH-1:0] wr_addr,
    input  logic [DATA_WIDTH-1:0] wr_data,
    input  logic                  req_valid,
    output logic                  req_ready,
    input  logic [ADDR_WIDTH-1:0] req_addr,
    input  logic [TAG_WIDTH-1:0]  req_tag,
    output logic                  rsp_valid,
    input  logic                  rsp_ready,
    output logic [DATA_WIDTH-1:0] rsp_data,
    output logic [TAG_WIDTH-1:0]  rsp_tag
);
    logic [DATA_WIDTH-1:0] mem[0:(1<<ADDR_WIDTH)-1];
    logic [DATA_WIDTH-1:0] ram_data,pending_forward;
    logic [TAG_WIDTH-1:0] pending_tag;
    logic pending_valid,pending_collision,output_valid;
    logic output_can_advance,read_fire,same_address;

    assign output_can_advance=!output_valid || rsp_ready;
    assign req_ready=rst_n && (!pending_valid || output_can_advance);
    assign rsp_valid=rst_n && output_valid;
    assign read_fire=req_valid && req_ready;
    assign same_address=wr_en && (wr_addr==req_addr);

    always @(posedge clk) begin
        if (rst_n && wr_en) mem[wr_addr]<=wr_data;
    end
    // A forwarded write supplies the response and leaves the RAM read port disabled.
    always @(posedge clk) begin
        if (read_fire && !same_address) ram_data<=mem[req_addr];
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            pending_valid<=0;
            output_valid<=0;
            rsp_data<=0;
            rsp_tag<=0;
        end else begin
            if (output_can_advance) begin
                output_valid<=pending_valid;
                if (pending_valid) begin
                    rsp_data<=pending_collision ? pending_forward : ram_data;
                    rsp_tag<=pending_tag;
                end
            end
            if (req_ready) begin
                pending_valid<=req_valid;
                if (req_valid) begin
                    pending_collision<=same_address;
                    pending_forward<=wr_data;
                    pending_tag<=req_tag;
                end
            end
        end
    end
endmodule
