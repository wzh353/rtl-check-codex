`timescale 1ns/1ps
module ram_no_change_matrix_tb;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, wr_en = 0, rd_en = 0;
    logic [1:0] wr_addr = 0, wr_mask = 0, rd_addr = 0;
    logic [15:0] wr_data = 0;
    wire rsp_valid;
    wire [15:0] rsp_data;
    ram_no_change dut (.*);
    integer checked = 0;

    task automatic issue(input logic wr, input logic [1:0] address, mask, input logic [15:0] data,
                         input logic rd, input logic [1:0] read_address);
        @(negedge clk);
        rst_n = 1;
        {wr_en,wr_addr,wr_mask,wr_data,rd_en,rd_addr} = {wr,address,mask,data,rd,read_address};
    endtask

    task automatic receive(input logic [15:0] wanted);
        issue(0,0,0,0,0,0);
        repeat (2) @(posedge clk);
        #1;
        if (rsp_valid !== 1'b1 || rsp_data !== wanted)
            $fatal(1, "NO_CHANGE matrix expected=%h actual=%h valid=%b", wanted, rsp_data, rsp_valid);
        checked++;
    endtask

    initial begin
        for (integer first = 0; first < 4; first++) begin
            for (integer second = 0; second < 4; second++) begin
                if (first != second) begin
                    for (integer mask = 0; mask < 4; mask++) begin
                        issue(1,first[1:0],2'b11,16'h619e,0,0);
                        issue(1,second[1:0],2'b11,16'h742b,0,0);
                        issue(0,0,0,0,1,first[1:0]);
                        receive(16'h619e);
                        issue(1,second[1:0],mask[1:0],16'hc380,1,second[1:0]);
                        receive(mask == 0 ? 16'h742b : 16'h619e);
                        issue(0,0,0,0,1,second[1:0]);
                        receive({mask[1] ? 8'hc3 : 8'h74, mask[0] ? 8'h80 : 8'h2b});
                    end
                end
            end
        end
        $display("NO_CHANGE_MATRIX_PASS checks=%0d", checked);
        $finish;
    end
endmodule
