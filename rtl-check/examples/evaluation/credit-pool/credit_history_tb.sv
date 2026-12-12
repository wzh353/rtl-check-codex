`timescale 1ns/1ps
module credit_history_tb;
    reg clk=0, rst=1, take=0, give=0;
    wire take_ok, give_ok;
    wire [1:0] free_slots, used_slots;
    credit_pool dut(.*);
    integer balance=0, level, request, fill;
    reg [15:0] checked=0;
    task tick(input reset_now, ask, offer);
        reg accepted, returned;
        rst=reset_now; take=ask; give=offer; #4;
        accepted=ask && balance<3;
        returned=offer && balance>0;
        if (!reset_now && {take_ok,give_ok} !== {accepted,returned})
            $fatal(1,"Credit decisions at balance %0d",balance);
        clk=1;
        balance=reset_now ? 0 : balance+accepted-returned;
        #1;
        if (used_slots !== balance[1:0] || free_slots !== 3-balance)
            $fatal(1,"Credit balance expected used=%0d free=%0d got %0d/%0d",balance,3-balance,used_slots,free_slots);
        clk=0; #5;
    endtask
    initial begin
        for (level=0; level<4; level=level+1) begin
            for (request=0; request<4; request=request+1) begin
                tick(1,1,1);
                for (fill=0; fill<level; fill=fill+1) tick(0,1,0);
                tick(0,request[1],request[0]);
                checked[4*level+request]=1;
            end
        end
        if (checked !== 16'hffff) $fatal(1,"Missing credit transition");
        $display("CREDIT_HISTORY balances=4 request_pairs=4 transitions=16");
        $display("HISTORY_PASS");
        $finish;
    end
endmodule
