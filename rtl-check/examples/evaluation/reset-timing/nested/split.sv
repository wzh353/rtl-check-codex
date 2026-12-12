module reset_unit(input wire clk, arst, output wire rst);
    reg [1:0] stages;
    always @(negedge clk or posedge arst)
       if (arst) stages <= 2'b11;
       else stages <= {stages[0],1'b0};
    assign rst = stages[1];
endmodule
module sensor #(parameter SET = 0) (input wire clk, data, clear, output reg state);
    always @(negedge clk or posedge clear)
       if (clear) state <= SET;
       else state <= data;
endmodule
module tile(input wire clk, arst, input wire [1:0] data, output wire [1:0] capture);
    wire rst;
    reset_unit domain(.clk(clk), .arst(arst), .rst(rst));
    genvar i; generate
    for(i=0;i<2;i=i+1) begin: lanes
        sensor #(.SET(i)) u(.clk(clk),.data(data[i]),.clear(rst),.state(capture[i]));
    end endgenerate
endmodule
module split(input wire clk, arst, input wire [1:0] data, output wire [1:0] capture);
    tile block(.clk(clk),.arst(arst),.data(data),.capture(capture));
endmodule
