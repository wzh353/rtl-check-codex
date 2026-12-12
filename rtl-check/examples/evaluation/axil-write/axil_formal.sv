module axil_formal (
    input wire clk,rst_n,awvalid,wvalid,bready,
    input wire [3:0] awaddr,wstrb,
    input wire [31:0] wdata,
    input wire [1:0] lane,
    output wire awready,wready,bvalid,
    output wire [1:0] bresp,
    output wire [31:0] reg0,reg1
);
    axil_write dut(.*);
    reg seen=0, have_a, have_w, response_due, is_error, byte_enabled;
    reg [3:0] addr;
    reg [7:0] data_byte, byte0, byte1;
    reg was_aw_stalled, was_w_stalled, was_b_stalled, was_w_only;
    reg [3:0] prev_addr;
    reg [35:0] prev_word;
    reg [1:0] prev_lane,prev_resp;
    wire pair_ready=have_a && have_w && (!response_due || bready);
    always @(posedge clk) begin
        seen<=1;
        prev_lane<=lane;
        prev_addr<=awaddr;
        prev_word<={wdata,wstrb};
        prev_resp<=bresp;
        was_aw_stalled<=rst_n && awvalid && !awready;
        was_w_stalled<=rst_n && wvalid && !wready;
        was_b_stalled<=rst_n && bvalid && !bready;
        was_w_only<=rst_n && have_w && !have_a && !awvalid;
        if (!rst_n) begin
            have_a<=0; have_w<=0; response_due<=0; byte0<=0; byte1<=0;
        end else begin
            have_a<=(have_a || (awvalid && awready)) && !pair_ready;
            have_w<=(have_w || (wvalid && wready)) && !pair_ready;
            response_due<=pair_ready || (response_due && !bready);
            if (awvalid && awready) addr<=awaddr;
            if (wvalid && wready) begin data_byte<=wdata[8*lane+:8]; byte_enabled<=wstrb[lane]; end
            if (pair_ready) begin
                is_error<=addr!=0 && addr!=4;
                if (byte_enabled && addr==0) byte0<=data_byte;
                if (byte_enabled && addr==4) byte1<=data_byte;
            end
        end
    end

    always @* begin
        if (!seen) assume (!rst_n);
        if (seen) begin
            assume (lane==prev_lane);
            if (rst_n && was_aw_stalled) assume (awvalid && awaddr==prev_addr);
            if (rst_n && was_w_stalled) assume (wvalid && {wdata,wstrb}==prev_word);
            address_slot: assert (awready==!have_a);
            data_slot: assert (wready==!have_w);
            response_count: assert (bvalid==response_due);
            if (response_due) response_code: assert (bresp==(is_error ? 2 : 0));
            register_bytes: assert ({reg0[8*lane+:8],reg1[8*lane+:8]}=={byte0,byte1});
            if (was_b_stalled) held_response: assert (bvalid && bresp==prev_resp);
            if (rst_n && was_w_only) w_before_aw: cover (have_w && !have_a && awvalid && awready);
            if (rst_n && was_b_stalled) replace_after_stall: cover (pair_ready && bvalid && bready && !is_error && addr!=0 && addr!=4);
        end
    end
endmodule
