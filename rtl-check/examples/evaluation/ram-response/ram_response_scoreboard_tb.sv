`timescale 1ns/1ps
module ram_response_scoreboard_tb;
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,wr_en=0,req_valid=0,rsp_ready=0;
    logic [8:0] wr_addr=0,req_addr=0;
    logic [15:0] wr_data=0;
    logic [3:0] req_tag=0;
    wire req_ready,rsp_valid;
    wire [15:0] rsp_data;
    wire [3:0] rsp_tag;
    ram_response dut(.*);

    logic [15:0] reference_memory[0:511],expected_data[0:1];
    logic [3:0] expected_tag[0:1];
    integer eligible_cycle[0:1];
    integer cycle=0,occupancy=0,requests=0,responses=0,flushed=0;
    integer collisions=0,other_bank=0,full_stalls=0,held_responses=0,full_replacements=0;
    bit request_accepted=0;

    task automatic sample;
        bit visible,read_ready,pop;
        if (!rst_n) begin
            if ({req_ready,rsp_valid} !== 2'b00) $fatal(1,"Independent reset admitted traffic");
            request_accepted=0;
            flushed+=occupancy;
            occupancy=0;
        end else begin
            cycle++;
            visible=(occupancy!=0) && (cycle>=eligible_cycle[0]);
            pop=visible && rsp_ready;
            read_ready=(occupancy<2) || pop;
            if ({req_ready,rsp_valid} !== {read_ready,visible})
                $fatal(1,"Independent credit or result latency mismatch cycle=%0d queued=%0d expected=%b%b actual=%b%b",
                       cycle,occupancy,read_ready,visible,req_ready,rsp_valid);
            if (visible && {rsp_tag,rsp_data} !== {expected_tag[0],expected_data[0]})
                $fatal(1,"Independent response mismatch cycle=%0d tag=%h expected=%h actual_tag=%h actual=%h",
                       cycle,expected_tag[0],expected_data[0],rsp_tag,rsp_data);
            request_accepted=req_valid && req_ready;
            if (visible && !rsp_ready) held_responses++;
            if (occupancy==2 && req_valid && !read_ready) full_stalls++;
            if (occupancy==2 && pop && request_accepted) full_replacements++;
            if (pop) begin
                expected_data[0]=expected_data[1];
                expected_tag[0]=expected_tag[1];
                eligible_cycle[0]=eligible_cycle[1];
                occupancy--;
                responses++;
            end
            if (wr_en) reference_memory[wr_addr]=wr_data;
            if (request_accepted) begin
                if (wr_en && wr_addr==req_addr) collisions++;
                if (wr_en && wr_addr[8]!=req_addr[8] && wr_addr[7:0]==req_addr[7:0]) other_bank++;
                expected_data[occupancy]=reference_memory[req_addr];
                expected_tag[occupancy]=req_tag;
                eligible_cycle[occupancy]=cycle+2;
                occupancy++;
                requests++;
            end
        end
    endtask
    task automatic tick(input bit reset_n,write_en,
                        input logic [8:0] write_addr,input logic [15:0] write_data,
                        input bit read_valid,input logic [8:0] read_addr,input logic [3:0] read_tag,
                        input bit response_ready);
        @(negedge clk);
        rst_n=reset_n;
        wr_en=write_en;
        wr_addr=write_addr;
        wr_data=write_data;
        req_valid=read_valid;
        req_addr=read_addr;
        req_tag=read_tag;
        rsp_ready=response_ready;
        @(posedge clk);
        sample();
    endtask

    initial begin
        logic [31:0] rng;
        bit offered;
        logic [8:0] address,write_address;
        logic [3:0] tag;
        tick(0,0,0,0,0,0,0,0);
        for (integer i=0;i<512;i++)
            tick(1,1,9'(i),16'h1000+16'(i),0,0,0,1);
        for (integer i=0;i<512;i++)
            tick(1,1,9'(i)^9'h100,16'h4000+16'(i),1,9'(i),4'(i),1);
        for (integer i=0;i<512;i++)
            tick(1,1,9'(i),16'h8000+16'(i),1,9'(i),4'(i+1),1);
        repeat (2) tick(1,0,0,0,0,0,0,1);

        tick(1,0,0,0,1,9'd17,4'd5,0);
        tick(1,0,0,0,1,9'd273,4'd6,0);
        tick(0,1,9'd17,16'hf00d,1,9'd17,4'd7,1);
        tick(1,0,0,0,1,9'd17,4'd8,1);
        tick(1,0,0,0,1,9'd273,4'd9,1);

        rng=32'h5832ada7;
        offered=0;
        address=0;
        tag=0;
        for (integer i=0;i<512;i++) begin
            rng=32'd1664525*rng+32'd1013904223;
            if (!offered || request_accepted) begin
                offered=|rng[11:9];
                address=rng[30:22];
                tag=rng[21:18];
            end
            write_address=rng[17] ? address : {~address[8],address[7:0]};
            tick(1,rng[7],write_address,rng[31:16],offered,address,tag,rng[15:14]>=2);
        end
        if (offered && !request_accepted) tick(1,0,0,0,1,address,tag,1);
        repeat (3) tick(1,0,0,0,0,0,0,1);
        if (occupancy!=0 || requests!=responses+flushed || flushed!=2 ||
            collisions<512 || other_bank<512 || full_stalls<20 || held_responses<20 || full_replacements<20)
            $fatal(1,"Independent coverage incomplete pending=%0d requests=%0d responses=%0d flushed=%0d collision=%0d alias=%0d",
                   occupancy,requests,responses,flushed,collisions,other_bank);
        @(negedge clk);
        $display("RAM_RESPONSE_MATRIX requests=%0d responses=%0d flushed=%0d collision=%0d alias=%0d full_stalls=%0d holds=%0d replacements=%0d",
                 requests,responses,flushed,collisions,other_bank,full_stalls,held_responses,full_replacements);
        $display("RAM_RESPONSE_MATRIX_PASS");
        $finish;
    end
endmodule
