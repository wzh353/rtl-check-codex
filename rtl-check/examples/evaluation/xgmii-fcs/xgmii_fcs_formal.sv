module xgmii_fcs_formal #(
    parameter int MIN_BODY=2,
    parameter int MAX_BODY=2
) (
    input wire clk,rst_n,s_valid,m_ready,
    input wire [63:0] s_rxd,
    input wire [7:0] s_rxc,
    output wire s_ready,m_valid,m_good,m_terminated,
    output wire [2:0] m_error,m_start_lane,m_end_lane,
    output wire [15:0] m_length,
    output wire [31:0] m_seen_fcs,m_computed_fcs
);
    xgmii_frame_check64 #(.MIN_BODY(MIN_BODY),.MAX_BODY(MAX_BODY)) dut(.*);

    function automatic [31:0] reference_crc16(input [15:0] body);
        reg [31:0] work;
        work=32'hffffffff;
        for (integer i=0; i<16; i=i+1)
            work={work[30:0],1'b0} ^ (32'h04c11db7 & {32{work[31]^body[i]}});
        for (integer i=0; i<32; i=i+1) reference_crc16[i]=~work[31-i];
    endfunction

    reg [3:0] phase=0;
    reg [31:0] expected_crc,wire_fcs;
    wire [31:0] current_crc=reference_crc16(s_rxd[47:32]);
    wire bad_fcs=wire_fcs!=expected_crc;
    always @(posedge clk) begin
        if (phase<8) phase<=phase+4'd1;
        if (phase==2) expected_crc<=current_crc;
        if (phase==4) wire_fcs<={s_rxd[15:0],expected_crc[15:0]};
    end

    always @* begin
        assume (rst_n==(phase!=0));
        assume (m_ready==(phase>=7));
        assume (s_valid==(phase==1 || phase==2 || phase==4));
        case (phase)
            1: assume ({s_rxc,s_rxd}=={8'h1f,64'h555555fb07070707});
            2: begin
                assume (s_rxc==0 && s_rxd[31:0]==32'hd5555555);
                assume (s_rxd[63:48]==current_crc[15:0]);
            end
            4: begin
                assume (s_rxc==8'hfc && s_rxd[63:16]==48'h0707070707fd);
                assume (s_rxd[15:0]==expected_crc[31:16] || s_rxd[15:0]==(expected_crc[31:16]^16'h0100));
            end
            default: begin end
        endcase

        if (phase!=0) begin
            capacity: assert (s_ready==(phase!=5 && phase!=6));
            presentation: assert (m_valid==(phase>=5 && phase<=7));
        end
        if (phase>=5 && phase<=7) begin
            metadata: assert (m_terminated && m_length==2 && m_start_lane==4 && m_end_lane==2);
            crc_fields: assert (m_seen_fcs==wire_fcs && m_computed_fcs==expected_crc);
            disposition: assert (m_good==!bad_fcs && m_error==(bad_fcs ? 3'd5 : 3'd0));
        end
        good_after_bubble: cover (phase==5 && m_valid && !m_ready && !bad_fcs);
        mismatch_after_bubble: cover (phase==5 && m_valid && !m_ready && bad_fcs);
    end
endmodule
