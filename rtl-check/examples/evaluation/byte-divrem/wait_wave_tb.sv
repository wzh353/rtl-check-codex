`timescale 1ns/1ps
module wait_wave_tb;
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg [7:0] in_byte=0;
    wire in_ready, out_valid;
    wire [7:0] out_byte;
    stream_divrem dut(.*);
    always #5 clk=~clk;

    // Unsigned division by one returns the dividend followed by eight zeros.
    localparam [63:0] A=64'h0123456789abcdef;
    localparam [135:0] REQUEST={64'd1,A,8'hfe};
    localparam [127:0] RESPONSE={64'd0,A};
    integer i, received=0, sent=0, blocked=0;
    event drove, checked;
    string scene;
    reg [1:0] expected_control;
    reg [7:0] expected_data;

    task automatic step(input string label, input bit reset, offer, input [7:0] data,
                        input bit take, input [1:0] control, input [7:0] want);
        @(negedge clk);
        {rst,in_valid,in_byte,out_ready}={reset,offer,data,take};
        -> drove;
        @(posedge clk);
        scene=label;
        {expected_control,expected_data}={control,want};
        if ({in_ready,out_valid} !== expected_control)
            $fatal(1,"%s expected control=%b actual=%b",scene,expected_control,{in_ready,out_valid});
        if (expected_control[0] && out_byte !== expected_data)
            $fatal(1,"%s expected byte=%02h actual=%02h",scene,expected_data,out_byte);
        if (in_valid && in_ready) sent=sent+1;
        if (out_valid && out_ready) received=received+1;
        if (out_valid && !out_ready) blocked=blocked+1;
        -> checked;
    endtask

    initial begin
        step("reset",1,0,0,0,2'b00,0);
        for (i=0;i<17;i=i+1)
            step($sformatf("request byte %0d",i+1),0,1,REQUEST[8*i+:8],1,2'b10,0);
        repeat (66) step("compute",0,0,0,0,2'b00,0);
        for (i=0;i<16;i=i+1) begin
            if (i==2 || i==15)
                repeat (256) step($sformatf("hold byte %0d",i+1),0,0,0,0,2'b01,RESPONSE[8*i+:8]);
            step($sformatf("transfer byte %0d",i+1),0,0,0,1,2'b01,RESPONSE[8*i+:8]);
        end
        step("ready for next request",0,0,0,1,2'b10,0);
        @(negedge clk);
        if (sent!=17 || received!=16 || blocked!=512) $fatal(1,"WAIT_WAVE_COVERAGE");
        $display("WAIT_WAVE_PASS inputs=%0d outputs=%0d stalls=%0d",sent,received,blocked);
        $finish;
    end
endmodule
