module reset_domains (
    input  wire arst_n, aclk, bclk, a_data, b_data,
    output reg  a_reset_n, b_reset_n, a_q, b_q,
    output wire a_ok
);
    reg a_first, b_first, b_second;
    always @(posedge aclk or negedge arst_n) begin
        if (!arst_n) begin
            a_first <= 0;
            a_reset_n <= 0;
        end else begin
            a_first <= 1;
            a_reset_n <= a_first;
        end
    end

    always @(posedge bclk or negedge arst_n) begin
        if (!arst_n) begin
            b_first <= 0;
            b_second <= 0;
            b_reset_n <= 0;
        end else begin
            b_first <= 1;
            b_second <= b_first;
            b_reset_n <= b_second;
        end
    end

    always @(posedge aclk or negedge a_reset_n)
        if (!a_reset_n) a_q <= 0;
        else a_q <= a_data;
    always @(posedge bclk or negedge b_reset_n)
        if (!b_reset_n) b_q <= 0;
        else b_q <= b_data;

    assign a_ok = a_reset_n;
endmodule
