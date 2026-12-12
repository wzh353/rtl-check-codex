module ahb_lite_bank (
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        HSEL,
    input  wire [1:0]  HTRANS,
    input  wire [3:0]  HADDR,
    input  wire        HWRITE,
    input  wire [31:0] HWDATA,
    input  wire        HREADY,
    output wire        HREADYOUT,
    output wire [31:0] HRDATA,
    output wire        HRESP,
    output wire        write_commit
);
    reg [31:0] bank [0:3];
    reg active;
    reg data_write;
    reg [1:0] data_index;
    reg [1:0] remaining_waits;
    wire address_valid = HSEL && HTRANS[1];

    assign HREADYOUT = !active || remaining_waits == 0;
    assign HRESP = 1'b0;
    assign HRDATA = bank[data_index];
    assign write_commit = HRESETn && active && data_write && HREADY;

    always @(posedge HCLK) begin
        if (!HRESETn) begin
            active <= 1'b0;
            data_write <= 1'b0;
            data_index <= 2'b00;
            remaining_waits <= 2'b00;
            for (integer index=0; index<4; index=index+1)
                bank[index] <= 32'b0;
        end else begin
            if (write_commit) bank[data_index] <= HWDATA;
            if (active && remaining_waits != 0) remaining_waits <= remaining_waits - 1'b1;

            if (HREADY) begin
                active <= address_valid;
                if (address_valid) begin
                    data_write <= HWRITE;
                    data_index <= HADDR[3:2];
                    remaining_waits <= HADDR[3] ? 2'd2 : 2'd0;
                end
            end
        end
    end
endmodule
