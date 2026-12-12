module crc8_stream (
    input wire clk, rst_n, start, enable,
    input wire [7:0] data,
    output reg [7:0] crc
);
    function automatic [7:0] update_byte(input [7:0] old_crc, input [7:0] octet);
        reg [7:0] rem;
        integer i;
        begin
            rem = old_crc ^ octet;
            for (i=0; i<8; i=i+1)
                rem = rem[7] ? (rem << 1) ^ 8'h07 : rem << 1;
            update_byte = rem;
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n)
            crc <= 0;
        else if (enable)
            crc <= update_byte(start ? 8'h00 : crc, data);
        else if (start)
            crc <= 0;
    end
endmodule
