module credit_pool (
    input wire clk, rst, take, give,
    output wire take_ok, give_ok,
    output reg [1:0] free_slots, used_slots
);
    assign take_ok = take && free_slots != 0;
    assign give_ok = give && used_slots != 0;

    always @(posedge clk) begin
        if (rst) begin
            free_slots <= 3;
            used_slots <= 0;
        end else if (take_ok && !give_ok) begin
            free_slots <= free_slots - 1'b1;
            used_slots <= used_slots + 1'b1;
        end else if (give_ok && !take_ok) begin
            free_slots <= free_slots + 1'b1;
            used_slots <= used_slots - 1'b1;
        end
    end
endmodule
