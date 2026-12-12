module ram_response_formal(
    input wire clk,rst_n,wr_en,req_valid,rsp_ready,
    input wire [1:0] wr_addr,req_addr,req_tag,
    input wire [3:0] wr_data,
    output wire req_ready,rsp_valid,
    output wire [1:0] rsp_tag,
    output wire [3:0] rsp_data
);
    ram_response #(.ADDR_WIDTH(2),.DATA_WIDTH(4),.TAG_WIDTH(2)) dut(.*);

    reg started=0;
    reg [3:0] initialized=0;
    reg [3:0] shadow[0:3];
    reg [1:0] count=0;
    reg [6:0] first,second;
    reg first_mature=0;
    reg stalled_request=0,stalled_response=0;
    reg [3:0] previous_request;
    reg [5:0] previous_response;
    wire visible=(count!=0) && first_mature;
    wire pop=rst_n && visible && rsp_ready;
    wire expected_ready=rst_n && ((count<2) || pop);
    wire push=expected_ready && req_valid;
    wire collision=wr_en && wr_addr==req_addr;
    wire [6:0] sample={collision,req_tag,(collision ? wr_data : shadow[req_addr])};

    always @(posedge clk) begin
        started<=1;
        stalled_request<=rst_n && req_valid && !expected_ready;
        stalled_response<=rst_n && visible && !rsp_ready;
        previous_request<={req_addr,req_tag};
        previous_response<={rsp_tag,rsp_data};
        if (!rst_n) begin
            first_mature<=0;
            count<=0;
        end else begin
            if (wr_en) begin
                initialized[wr_addr]<=1;
                shadow[wr_addr]<=wr_data;
            end
            first_mature<=(count!=0);
            if (pop) first<=second;
            if (push) begin
                if (count==0 || (count==1 && pop)) begin
                    first<=sample;
                    first_mature<=0;
                end else second<=sample;
            end
            count<=count+{1'b0,push}-{1'b0,pop};
        end
    end

    always @* begin
        if (!started) starts_in_reset: assume (!rst_n);
        if (rst_n && stalled_request) stable_offer: assume (req_valid && {req_addr,req_tag}==previous_request);
        if (push) reads_defined_word: assume (collision || initialized[req_addr]);

        ready_matches: assert (req_ready==expected_ready);
        valid_matches: assert (rsp_valid==(rst_n && visible));
        if (rst_n && visible) response_matches: assert ({rsp_tag,rsp_data}==first[5:0]);
        if (rst_n && stalled_response) holds_pending_response: assert (rsp_valid && {rsp_tag,rsp_data}==previous_response);

        fills_under_stall: cover (rst_n && count==2 && req_valid && !rsp_ready);
        replaces_full: cover (rst_n && count==2 && push && pop);
        forwarded_while_stalled: cover (rst_n && visible && first[6] && !rsp_ready && wr_data!=first[3:0]);
    end
endmodule
