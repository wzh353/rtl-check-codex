module baser_control_formal(
    input wire clk,rst_n,s_valid,m_ready,
    input wire [1:0] s_header,
    input wire [63:0] s_payload,
    output wire s_ready,m_valid,m_bad_block,
    output wire [63:0] m_rxd,
    output wire [7:0] m_rxc,
    output wire [2:0] m_error
);
    baser_block_decoder dut(.*);

    // Each bit is the membership of that complete type byte.
    localparam [255:0] TYPES=256'h80000002_00041000_00100400_02000080_01000040_00200800_00082000_40000000;
    localparam [71:0] ERRORS={8'hff,{8{8'hfe}}};
    reg running=0;
    reg pending;
    reg [1:0] header;
    reg [63:0] payload;
    wire capacity=!pending || m_ready;
    wire presented=rst_n && pending;
    wire [7:0] block_type=payload[7:0];

    always @(posedge clk) begin
        running<=1;
        if (!rst_n) begin
            pending<=0;
            header<=0;
            payload<=0;
        end else if (capacity) begin
            pending<=s_valid;
            if (s_valid) begin
                header<=s_header;
                payload<=s_payload;
            end
        end
    end

    always @* begin
        if (!running) assume (!rst_n);
        if (running) begin
            correct_capacity: assert (s_ready==(rst_n && capacity));
            correct_presentation: assert (m_valid==presented);
            correct_error_flag: assert (m_bad_block==(presented && m_error!=0));
            if (presented) begin
                if (header==2'b10) raw_data: assert ({m_error,m_rxc,m_rxd}=={3'd0,8'd0,payload});
                if (header==2'b00 || header==2'b11) rejected_header: assert ({m_error,m_rxc,m_rxd}=={3'd1,ERRORS});
                if (header==2'b01 && !TYPES[block_type])
                    rejected_type: assert ({m_error,m_rxc,m_rxd}=={3'd2,ERRORS});
                if (header==2'b01 && TYPES[block_type]) eligible_type: assert (m_error!=3'd2);
            end
            alias_while_stalled: cover (presented && !m_ready && header==2'b01 && block_type==8'h1f);
            good_replacement: cover (presented && m_ready && s_valid && header==2'b10);
        end
    end
endmodule
