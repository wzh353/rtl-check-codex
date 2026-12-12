`timescale 1ns/1ps
module ahb_phases_tb;
    localparam [3:0] A=4'h0, B=4'h4, SLOW=4'h8;
    localparam [1:0] READY=2'b10, WAITING=2'b00, WRITE=2'b11;
    localparam [31:0] WORD_A=32'h1203a803, WORD_B=32'h3405b405, STALE=32'hdeadc0de;
    reg HCLK=0, HRESETn=0, HSEL=0, HWRITE=0, bus_ready=0;
    reg [1:0] HTRANS=0;
    reg [3:0] HADDR=0;
    reg [31:0] HWDATA=0;
    wire HREADYOUT, HRESP, write_commit;
    wire [31:0] HRDATA;
    wire HREADY = bus_ready && HREADYOUT;
    wire address_offer = HSEL && HTRANS[1];
    ahb_lite_bank dut(.*);
    always #5 HCLK = ~HCLK;

    string scene;
    reg exp_readyout, exp_commit;
    reg [31:0] exp_data;
    event drove, checked;

    function automatic [7:0] request(input bit write, input [3:0] address);
        return {1'b1,2'b10,write,address};
    endfunction

    function automatic [7:0] idle(input [3:0] address);
        return {1'b1,2'b00,1'b0,address};
    endfunction

    task automatic step(input string label, input [7:0] offer, input [31:0] word,
                        input [1:0] controls, input [31:0] read_word = 32'hxxxxxxxx);
        @(negedge HCLK);
        {HRESETn, HSEL, HTRANS, HWRITE, HADDR, HWDATA, bus_ready} = {1'b1, offer, word, 1'b1};
        -> drove;
        @(posedge HCLK);
        scene = label;
        {exp_readyout,exp_commit,exp_data} = {controls,read_word};
        -> checked;
        if ({HREADYOUT, write_commit, HRESP} !== {exp_readyout, exp_commit, 1'b0})
            $fatal(1,"%s expected ready=%b commit=%b actual ready=%b commit=%b resp=%b",
                   scene,exp_readyout,exp_commit,HREADYOUT,write_commit,HRESP);
        if (exp_data !== 32'hxxxxxxxx && HRDATA !== exp_data)
            $fatal(1,"%s expected read=%08h actual=%08h",scene,exp_data,HRDATA);
    endtask

    initial begin
        if ($test$plusargs("WAIT_TRANSFERS")) begin
            step("accept slow address",request(1,SLOW),STALE,READY);
            step("wait for slow write 1",request(1,B),WORD_A,WAITING);
            step("wait for slow write 2",request(1,B),WORD_A,WAITING);
            step("complete slow write and accept B",request(1,B),WORD_A,WRITE);
            step("complete B and accept slow read",request(0,SLOW),WORD_B,WRITE);
            step("wait for slow read 1",request(0,B),32'hxxxxxxxx,WAITING);
            step("wait for slow read 2",request(0,B),32'hxxxxxxxx,WAITING);
            step("complete slow read and accept B read",request(0,B),32'hxxxxxxxx,READY,WORD_A);
            step("complete B read",idle(B),32'hxxxxxxxx,READY,WORD_B);
        end else if ($test$plusargs("OVERLAP")) begin
            step("accept A",request(1,A),WORD_A,READY);
            step("complete A and accept B",request(1,B),WORD_A,WRITE);
            step("complete B",idle(B),WORD_A,WRITE);
            step("accept A read",request(0,A),STALE,READY);
            step("complete overlapped A read",request(0,B),STALE,READY,WORD_A);
            step("complete overlapped B read",idle(B),STALE,READY,WORD_A);
        end else begin
            step("accept standalone write",request(1,A),$test$plusargs("DATA_PHASE") ? STALE : WORD_A,READY);
            step("complete standalone write",idle(A),WORD_A,WRITE);
            step("accept standalone read",request(0,A),STALE,READY);
            step("complete standalone read",idle(A),STALE,READY,WORD_A);
        end
        step("idle after transfers",idle(A),32'hxxxxxxxx,READY);
        $display("AHB_PHASES_PASS");
        $finish;
    end
endmodule
