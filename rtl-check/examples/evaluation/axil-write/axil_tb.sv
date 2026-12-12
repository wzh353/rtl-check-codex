`timescale 1ns/1ps
module axil_tb;
    reg clk=0, rst_n=0, awvalid=0, wvalid=0, bready=0;
    reg [3:0] awaddr=0, wstrb=0;
    reg [31:0] wdata=0;
    wire awready, wready, bvalid;
    wire [1:0] bresp;
    wire [31:0] reg0, reg1;
    axil_write dut(.*);
    always #5 clk=!clk;
    string scene;
    reg exp_aw, exp_w, exp_b;
    reg [1:0] exp_resp;
    reg [31:0] exp0, exp1;
    event drove, checked;

    task automatic step(input string label, input bit reset_n, av, input [3:0] addr,
        input bit wv, input [31:0] data, input [3:0] strb, input bit br,
        input bit ar, wr, bv, input [1:0] resp, input [31:0] r0, r1);
        @(negedge clk);
        {rst_n,awvalid,awaddr,wvalid,wdata,wstrb,bready}={reset_n,av,addr,wv,data,strb,br};
        -> drove;
        @(posedge clk);
        scene=label;
        {exp_aw,exp_w,exp_b,exp_resp,exp0,exp1}={ar,wr,bv,resp,r0,r1};
        -> checked;
        if ({awready,wready,bvalid,reg0,reg1} !== {ar,wr,bv,r0,r1} || (bv && bresp !== resp))
            $fatal(1,"%0s AR=%b WR=%b B=%b RESP=%b R0=%08h R1=%08h",scene,awready,wready,bvalid,bresp,reg0,reg1);
    endtask

    localparam [31:0] D=32'h11223344, PART=32'h00220044, E=32'ha1b2c3d4;
    initial begin
        if ($test$plusargs("TRACE")) begin
            step("AW1 leads",1,1,4,0,0,0,0,     1,1,0,0,0,0);
            step("AW1 buffered",1,0,8,0,0,0,0,  0,1,0,0,0,0);
            step("W1 joins",1,0,8,1,D,5,0,       0,1,0,0,0,0);
            step("commit first pair",1,0,8,0,0,0,0,0,0,0,0,0,0);
            step("W2 while B1 held",1,0,0,1,E,10,0,1,1,1,0,0,PART);
            step("AW2 unmapped",1,1,8,0,0,0,0,   1,0,1,0,0,PART);
            step("second pair waits",1,0,0,0,0,0,0,0,0,1,0,0,PART);
            step("B1 retires commit second",1,0,0,0,0,0,1,0,0,1,0,0,PART);
            step("B2 retires",1,0,0,0,0,0,1,     1,1,1,2,0,PART);
            step("orphan AW before reset",1,1,4,0,0,0,0,1,1,0,0,0,PART);
            step("reset discards partial pair",0,0,0,1,E,15,1,0,1,0,0,0,PART);
            step("first W after reset",1,0,0,1,E,10,1,1,1,0,0,0,0);
            step("first AW after reset",1,1,0,0,0,0,1,1,0,0,0,0,0);
            step("commit after reset",1,0,4,0,0,0,1,0,0,0,0,0,0);
            step("post-reset response",1,0,0,0,0,0,1,1,1,1,0,32'ha100c300,0);
        end else if ($test$plusargs("AW_FIRST")) begin
            step("AW alone",1,1,4,0,0,15,1,1,1,0,0,0,0);
            step("AW stored",1,0,8,0,0,15,1,0,1,0,0,0,0);
            step("late W",1,0,8,1,D,15,1,0,1,0,0,0,0);
            step("pending address",1,0,8,0,D,15,1,0,0,0,0,0,0);
            step("check saved address",1,0,8,0,D,15,1,1,1,1,0,0,D);
        end else if ($test$plusargs("W_FIRST")) begin
            step("W alone",1,0,0,1,D,5,1,1,1,0,0,0,0);
            step("late AW",1,1,0,0,E,10,1,1,0,0,0,0,0);
            step("pending data and strobes",1,0,0,0,E,10,1,0,0,0,0,0,0);
            step("check saved byte lanes",1,0,0,0,E,10,1,1,1,1,0,PART,0);
        end else if ($test$plusargs("BLOCK_B")) begin
            step("accept mapped pair",1,1,0,1,D,15,0,1,1,0,0,0,0);
            step("commit mapped pair",1,0,0,0,D,15,0,0,0,0,0,0,0);
            step("accept unmapped pair",1,1,8,1,E,15,0,1,1,1,0,D,0);
            step("hold first B",1,0,8,0,E,15,0,0,0,1,0,D,0);
            step("check blocked B",1,0,8,0,E,15,0,0,0,1,0,D,0);
            step("retire first B",1,0,8,0,E,15,1,0,0,1,0,D,0);
            step("retire second B",1,0,8,0,E,15,1,1,1,1,2,D,0);
        end else begin
            step("accept together",1,1,4,1,D,$test$plusargs("ZERO")?0:15,1,1,1,0,0,0,0);
            step("stored pair",1,0,4,0,D,$test$plusargs("ZERO")?0:15,1,0,0,0,0,0,0);
            step("check response",1,0,4,0,D,$test$plusargs("ZERO")?0:15,1,1,1,1,0,0,$test$plusargs("ZERO")?0:D);
            step("response consumed",1,0,4,0,D,15,1,1,1,0,0,0,$test$plusargs("ZERO")?0:D);
        end
        #1;
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
