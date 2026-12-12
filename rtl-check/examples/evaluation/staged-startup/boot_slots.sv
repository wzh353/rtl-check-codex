module boot_slots (
    input wire clk, por_n, init_aux, push,
    input wire [1:0] data,
    output reg ready,
    output reg [1:0] slot
);
    always @(posedge clk) ready <= por_n;

    always @(posedge clk) begin
        if (ready && init_aux) slot <= 2'b00;
        else if (ready && push) slot <= data;
    end
endmodule
