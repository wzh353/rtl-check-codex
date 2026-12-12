module baser_scrambler_formal #(
    parameter int DATA_WIDTH=16
) (
    input  wire                  clk,rst_n,s_valid,m_ready,
    input  wire [1:0]            s_header,
    input  wire [DATA_WIDTH-1:0] s_payload,error_mask,
    output wire                  s_ready,link_valid,link_ready,m_valid,
    output wire [1:0]            link_header,m_header,
    output wire [DATA_WIDTH-1:0] link_payload,wire_payload,m_payload
);
    baser_payload_loop #(.DATA_WIDTH(DATA_WIDTH)) dut(.*);

    reg started=0;
    reg first_valid, second_valid;
    reg [1:0] first_header, second_header;
    reg [DATA_WIDTH-1:0] first_payload,second_payload;
    reg [57:0] error_tape;
    reg delayed_without_injection;
    wire [57+DATA_WIDTH:0] extended_errors={error_mask,error_tape};
    wire [DATA_WIDTH-1:0] delayed_effect=extended_errors[19+:DATA_WIDTH]^extended_errors[0+:DATA_WIDTH];
    wire expected_link_ready=!second_valid || m_ready;
    wire expected_source_ready=!first_valid || expected_link_ready;

    always @(posedge clk) begin
        started<=1;
        if (!rst_n) begin
            first_valid<=0;
            second_valid<=0;
            first_header<=0;
            second_header<=0;
            first_payload<=0;
            second_payload<=0;
            error_tape<=0;
            delayed_without_injection<=0;
        end else begin
            if (expected_link_ready) begin
                second_valid<=first_valid;
                if (first_valid) begin
                    second_header<=first_header;
                    second_payload<=first_payload^error_mask^delayed_effect;
                    error_tape<=extended_errors[DATA_WIDTH+:58];
                    delayed_without_injection<=(error_mask==0) && (delayed_effect!=0);
                end
            end
            if (expected_source_ready) begin
                first_valid<=s_valid;
                if (s_valid) begin
                    first_header<=s_header;
                    first_payload<=s_payload;
                end
            end
        end
    end

    always @* begin
        if (!started) assume (!rst_n);
        if (started) begin
            correct_capacity: assert ({s_ready,link_ready}=={rst_n&&expected_source_ready,rst_n&&expected_link_ready});
            correct_presentation: assert ({link_valid,m_valid}=={rst_n&&first_valid,rst_n&&second_valid});
            if (rst_n && first_valid) correct_link_header: assert (link_header==first_header);
            if (rst_n && second_valid) begin
                correct_payload: assert (m_payload==second_payload);
                correct_output_header: assert (m_header==second_header);
            end
            both_stalled: cover (rst_n && s_valid && !s_ready && link_valid && !link_ready && m_valid && !m_ready);
            replace_both: cover (rst_n && s_valid && s_ready && link_valid && link_ready && m_valid && m_ready);
            delayed_error: cover (rst_n && m_valid && m_ready && delayed_without_injection);
        end
    end
endmodule
