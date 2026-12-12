module priority_select (
    input  wire [3:0] requests,
    output wire       valid,
    output reg  [1:0] index
);
    assign valid = |requests;
    always @* begin
        if      (requests[0]) index = 0;
        else if (requests[1]) index = 1;
        else if (requests[2]) index = 2;
        else if (requests[3]) index = 3;
        else                  index = 0;
    end
endmodule
