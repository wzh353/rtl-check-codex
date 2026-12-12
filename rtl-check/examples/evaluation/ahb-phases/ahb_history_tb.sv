`timescale 1ns/1ps
module ahb_history_tb;
    localparam [1:0] NONSEQ=2'b10, SEQ=2'b11, BUSY=2'b01;
    reg HCLK=0, HRESETn=0, HSEL=0, HWRITE=0, bus_ready=0;
    reg [1:0] HTRANS=0;
    reg [3:0] HADDR=0;
    reg [31:0] HWDATA=0;
    wire HREADYOUT, HRESP, write_commit;
    wire [31:0] HRDATA;
    wire HREADY = bus_ready && HREADYOUT;
    ahb_lite_bank dut(.*);
    always #5 HCLK = ~HCLK;

    reg [3:0] addresses [0:31];
    reg [1:0] kinds [0:31];
    reg writes [0:31];
    reg [31:0] payloads [0:31];
    reg [31:0] words [0:3];
    integer count=0, offered=0, phase=-1, waits=0;
    integer starts=0, readbacks=0, commits=0, local_waits=0, upstream_waits=0, turnover=0;
    reg [3:0] phase_addr;
    bit phase_write=0;
    bit expected_commit;

    task automatic enqueue(input [3:0] address, input bit write, input [31:0] word,
                           input [1:0] kind = NONSEQ);
        {addresses[count],writes[count],payloads[count],kinds[count]} = {address,write,word,kind};
        count = count+1;
    endtask

    initial begin
        for (integer i=0; i<4; i=i+1) words[i]=0;
        enqueue(8,1,32'h81a70001);
        enqueue(12,1,0,BUSY);
        enqueue(12,1,32'hc1b90002,SEQ);
        enqueue(8,0,0);
        enqueue(0,1,32'h01c30003);
        enqueue(4,0,0);
        enqueue(4,1,32'h41d50004);
        enqueue(0,0,0);
        enqueue(8,1,32'h81e10005);
        enqueue(12,0,0);
        enqueue(8,0,0);
        enqueue(4,0,0);
        enqueue(0,0,0);
        enqueue(12,0,0);

        for (integer cycle=0; cycle<50; cycle=cycle+1) begin
            @(negedge HCLK);
            HRESETn = 1;
            // Model a previous peripheral keeping global HREADY low at the start.
            bus_ready = cycle>=2;
            if (offered<count)
                {HSEL,HTRANS,HWRITE,HADDR} = {1'b1,kinds[offered],writes[offered],addresses[offered]};
            else {HSEL,HTRANS,HWRITE,HADDR} = 0;
            HWDATA = phase>=0 && phase_write ? payloads[phase] : 32'hbad10000 + cycle;

            @(posedge HCLK);
            if ((^{HREADYOUT,HREADY,write_commit}) === 1'bx || HRESP !== 1'b0)
                $fatal(1,"invalid ready, response or side effect");
            if (phase<0 && HREADYOUT !== 1'b1)
                $fatal(1,"unaccepted address took effect expected idle ready=1 actual ready=%b global=%b",HREADYOUT,HREADY);
            expected_commit = phase>=0 && phase_write && HREADY;
            if (write_commit !== expected_commit)
                $fatal(1,"write side effect outside completion expected=%b actual=%b ready=%b",expected_commit,write_commit,HREADY);

            if (phase>=0 && !HREADYOUT) begin
                waits = waits+1;
                local_waits = local_waits+1;
            end
            if (phase<0 && HREADYOUT && !HREADY && HSEL && HTRANS[1]) upstream_waits = upstream_waits+1;

            if (HREADY) begin
                if (phase>=0) begin
                    if (waits != (phase_addr[3] ? 2 : 0))
                        $fatal(1,"wait duration addr=%h expected=%0d actual=%0d",phase_addr,phase_addr[3] ? 2 : 0,waits);
                    if (phase_write) begin
                        words[phase_addr[3:2]] = HWDATA;
                        commits = commits+1;
                    end else begin
                        if (HRDATA !== words[phase_addr[3:2]])
                            $fatal(1,"history addr=%h expected read=%08h actual=%08h",phase_addr,words[phase_addr[3:2]],HRDATA);
                        readbacks = readbacks+1;
                    end
                    if (HSEL && HTRANS[1]) turnover = turnover+1;
                end
                phase = -1;
                waits = 0;
                if (HSEL && HTRANS[1]) begin
                    phase = offered;
                    phase_addr = HADDR;
                    phase_write = HWRITE;
                    starts = starts+1;
                end
                if (offered<count) offered = offered+1;
            end
        end
        if (offered != count || phase>=0 || starts!=13 || commits!=5 || readbacks!=8 || local_waits!=14 || upstream_waits!=2 || turnover!=11)
            $fatal(1,"incomplete AHB history accepted=%0d writes=%0d reads=%0d local=%0d global=%0d overlap=%0d",
                starts,commits,readbacks,local_waits,upstream_waits,turnover);
        $display("AHB_HISTORY accepted=%0d commits=%0d reads=%0d local_waits=%0d upstream_waits=%0d turnover=%0d",
            starts,commits,readbacks,local_waits,upstream_waits,turnover);
        $display("AHB_HISTORY_PASS");
        $finish;
    end
endmodule
