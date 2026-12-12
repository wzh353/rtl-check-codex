`timescale 1ns/1ps
module wait_public_tb;
  reg clk=0, rst=1, in_valid=0, out_ready=0;
  reg [7:0] in_byte=0;
  wire in_ready,out_valid;
  wire [7:0] out_byte;
  stream_divrem dut(.*);
  always #5 clk=~clk;
  integer delay,n,k;
  // Divide a distinct sequence of bytes by one. The last eight output bytes are zero.
  localparam [63:0] A=64'h0123456789abcdef;
  localparam [135:0] REQUEST={64'd1,A,8'hfe};
  localparam [127:0] RESPONSE={64'd0,A};
  task automatic step(input v,input [7:0] d,input ready,input [1:0] expected,input [7:0] data);
    begin
      @(negedge clk); rst=0; in_valid=v; in_byte=d; out_ready=ready;
      @(posedge clk);
      if ({in_ready,out_valid} !== expected || (expected[0] && out_byte !== data))
        $fatal(1,"WAIT_MISMATCH length=%0d index=%0d gap=%0d handshake=%b%b expected=%02h actual=%02h",delay,n,k,in_ready,out_valid,data,out_byte);
    end
  endtask
  initial begin
    if (!$value$plusargs("N=%d",delay)) delay=256;
    if (delay<0 || delay>65536) $fatal(1,"Invalid delay");
    repeat(2) @(posedge clk);
    for(n=0;n<17;n=n+1) begin
      if(n==9) for(k=0;k<delay;k=k+1) step(0,8'h5a,1,2'b10,0);
      step(1,REQUEST[n*8+:8],1,2'b10,0);
    end
    repeat(66) step(0,0,0,2'b00,0);
    for(n=0;n<16;n=n+1) begin
      if(n==2 || n==15) for(k=0;k<delay;k=k+1) step(0,0,0,2'b01,RESPONSE[n*8+:8]);
      step(0,0,1,2'b01,RESPONSE[n*8+:8]);
    end
    step(0,0,1,2'b10,0);
    $display("WAIT_PASS length=%0d",delay);
    $finish;
  end
endmodule
