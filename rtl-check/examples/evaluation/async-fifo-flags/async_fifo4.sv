module async_fifo4(
    input wire wclk, rclk, rst_n, wreq, rreq,
    input wire [7:0] wdata,
    output reg wfull, rempty,
    output reg [7:0] rdata
);
    reg [7:0] mem [0:3];
    reg [2:0] wb, rb;
    reg [2:0] wgray, rgray;
    reg [2:0] rg1, rg2, wg1, wg2;
    wire put = wreq && !wfull;
    wire get = rreq && !rempty;
    wire [2:0] wn = wb + put;
    wire [2:0] rn = rb + get;
    wire [2:0] wnext = wn ^ (wn >> 1);
    wire [2:0] rnext = rn ^ (rn >> 1);
    // A separation of four words complements the high two Gray bits.
    wire next_full = wnext == {~rg2[2:1], rg2[0]};
    wire next_empty = rnext == wg2;

    always @(posedge wclk or negedge rst_n) begin
        if (!rst_n) begin
            wb <= 0;
            wgray <= 0;
            rg1 <= 0;
            rg2 <= 0;
            wfull <= 0;
        end else begin
            wb <= wn;
            wgray <= wnext;
            rg1 <= rgray;
            rg2 <= rg1;
            wfull <= next_full;
        end
    end

    always @(posedge wclk)
        if (rst_n && put) mem[wb[1:0]] <= wdata;

    always @(posedge rclk or negedge rst_n) begin
        if (!rst_n) begin
            rb <= 0;
            rgray <= 0;
            wg1 <= 0;
            wg2 <= 0;
            rempty <= 1;
            rdata <= 0;
        end else begin
            rb <= rn;
            rgray <= rnext;
            wg1 <= wgray;
            wg2 <= wg1;
            rempty <= next_empty;
            if (get) rdata <= mem[rb[1:0]];
        end
    end
endmodule
