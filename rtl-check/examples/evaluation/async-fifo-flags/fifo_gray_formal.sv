// This monitor observes the real source and both synchronizer registers.
// SAT clocks can rise, fall or pause independently. The history samples
// every global step, including steps with no physical clock edge.
module fifo_gray_formal(
    input wire wclk, rclk, rst_n, wreq, rreq,
    input wire [7:0] wdata,
`ifdef __ICARUS__
    input wire snapshot,
`endif
    output wire [25:0] state,
    output wire source_ok, sync_ok, flags_ok, reset_ok,
    output wire write_jump, read_jump, write_four, read_four,
    output wire write_wrap, read_wrap, coincident, stopped_reset
);
    wire [2:0] wb, rb, wgray, rgray, wg1, wg2, rg1, rg2;
    wire wfull, rempty;
    wire [7:0] rdata;
    async_fifo4 dut(
        .wclk(wclk), .rclk(rclk), .rst_n(rst_n), .wreq(wreq), .rreq(rreq),
        .wdata(wdata), .wfull(wfull), .rempty(rempty), .rdata(rdata)
`ifndef __ICARUS__
        // Yosys expose adds read-only ports to the in-memory design.
        , .wb(wb), .rb(rb), .wgray(wgray), .rgray(rgray),
        .wg1(wg1), .wg2(wg2), .rg1(rg1), .rg2(rg2)
`endif
    );
`ifdef __ICARUS__
    assign {wb, rb, wgray, rgray} = {dut.wb, dut.rb, dut.wgray, dut.rgray};
    assign {wg1, wg2, rg1, rg2} = {dut.wg1, dut.wg2, dut.rg1, dut.rg2};
`endif
    assign state = {wb, rb, wgray, rgray, wg1, wg2, rg1, rg2, wfull, rempty};
    reg pwclk, prclk, prst, pwreq, prreq, pfull, pempty;
    reg [2:0] pwb, prb, pwgray, prgray, pwg1, pwg2, prg1, prg2;
    reg seen = 0, cleared = 0;
    wire idle = wclk == pwclk && rclk == prclk;
    wire active = seen && rst_n && prst;
    wire we = !pwclk && wclk;
    wire re = !prclk && rclk;
    wire put = we && pwreq && !pfull;
    wire get = re && prreq && !pempty;

`ifdef __ICARUS__
    always @(posedge snapshot) begin
`else
    always @($global_clock) begin
`endif
        seen <= 1;
        {pwclk, prclk, prst, pwreq, prreq} <= {wclk, rclk, rst_n, wreq, rreq};
        {pwb, prb, pwgray, prgray, pwg1, pwg2, prg1, prg2, pfull, pempty} <= state;
        cleared <= seen && prst && !rst_n && idle && |pwg2 && |prg2;
    end

    function automatic [2:0] binary(input [2:0] g);
        binary = {g[2], ^g[2:1], ^g};
    endfunction
    function automatic onehot0(input [2:0] x);
        onehot0 = (x & (x - 3'd1)) == 0;
    endfunction

    // Acceptance is decided from the old request and local flag.
    wire [2:0] expected_w = pwb + put;
    wire [2:0] expected_r = prb + get;
    assign source_ok = !active ||
        (wb == expected_w && rb == expected_r &&
         binary(wgray) == expected_w && binary(rgray) == expected_r &&
         onehot0(wgray ^ pwgray) && onehot0(rgray ^ prgray));
    // With simultaneous edges, both sides still sample the previous source.
    assign sync_ok = !active ||
        ({wg1,wg2} == (re ? {pwgray,pwg1} : {pwg1,pwg2}) &&
         {rg1,rg2} == (we ? {prgray,prg1} : {prg1,prg2}));
    wire [2:0] write_distance = expected_w - binary(prg2);
    assign flags_ok = !active ||
        (wfull == (we ? write_distance == 3'd4 : pfull) &&
         rempty == (re ? expected_r == binary(pwg2) : pempty));
    // Reset acts immediately. The old low level also owns a simultaneous
    // clock edge and release. The first state is constrained to reset.
    assign reset_ok = active || state == 26'd1;

    // onehot0 is deliberately *not* required of consecutive destination samples.
    assign write_jump = active && re && !onehot0(wg2 ^ pwg2);
    assign read_jump  = active && we && !onehot0(rg2 ^ prg2);
    wire [2:0] write_gap = binary(wg2) - binary(pwg2);
    wire [2:0] read_gap  = binary(rg2) - binary(prg2);
    assign write_four = write_jump && write_gap == 4;
    assign read_four  = read_jump && read_gap == 4;
    assign write_wrap = write_four && wg2 == 0;
    assign read_wrap = read_four && rg2 == 0;
    assign coincident = active && put && get && wg1 == pwgray && rg1 == prgray;
    assign stopped_reset = cleared && rst_n && idle && reset_ok;
endmodule

`ifdef __ICARUS__
`timescale 1ns/1ps
// Only the DUT inputs and state come from the witness. The replay recompiles
// the untouched RTL and checks the entire 26-bit state at every settled step.
module fifo_gray_replay;
    reg wclk=0, rclk=0, rst_n=1, wreq=0, rreq=0, snapshot=0;
    reg [7:0] wdata=0;
    wire [25:0] state;
    wire source_ok, sync_ok, flags_ok, reset_ok;
    wire write_jump, read_jump, write_four, read_four;
    wire write_wrap, read_wrap, coincident, stopped_reset;
    fifo_gray_formal monitor (.*);
    reg [38:0] vectors [0:32];
    reg [25:0] predicted;
    reg reached;
    integer steps;
    reg [8*16-1:0] target;
    initial begin
        if (!$value$plusargs("target=%s", target) ||
            !$value$plusargs("steps=%d", steps) || steps < 2 || steps > 33)
            $fatal(1, "Missing or invalid replay arguments");
        $readmemb({target,".mem"}, vectors, 0, steps-1);
        $dumpfile({target,"-replay.vcd"});
        $dumpvars(0, fifo_gray_replay);
        for (integer t=0; t<steps; t++) begin
            // Capture history before either clock moves. Settle any physical
            // edges with the prior requests/reset, then apply this step's inputs.
            if (t != 0) begin
                #1 snapshot=1;
                #1 snapshot=0;
            end
            #1 {wclk, rclk} = vectors[t][38:37];
            #1 {rst_n, wreq, rreq, wdata, predicted} = vectors[t][36:0];
            #1;
            if (t == 0 && {wclk,rclk,rst_n} !== 0)
                $fatal(1,"Trace lacks the initial asynchronous reset");
            if (state !== predicted || ^predicted === 1'bx)
                $fatal(1,"SAT state mismatch at step %0d expected=%b actual=%b",t+1,predicted,state);
            if ({source_ok,sync_ok,flags_ok,reset_ok} !== 4'b1111)
                $fatal(1,"Control mismatch at step %0d",t+1);
            case (target)
                "write_jump": reached = write_jump;
                "read_jump": reached = read_jump;
                "write_four": reached = write_four;
                "read_four": reached = read_four;
                "write_wrap": reached = write_wrap;
                "read_wrap": reached = read_wrap;
                "coincident": reached = coincident;
                "stopped_reset": reached = stopped_reset;
                default: $fatal(1,"Unknown target");
            endcase
            if (reached !== (t == steps-1))
                $fatal(1,"Unexpected hit or miss at step %0d",t+1);
            $display("STEP %0d wclk=%b rclk=%b rst_n=%b state=%b",t+1,wclk,rclk,rst_n,state);
        end
        $display("PASS replay %0s earliest=%0d",target,steps);
        $finish;
    end
endmodule
`endif
