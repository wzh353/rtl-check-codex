module ahb_lite_switch (
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire [5:0]  HADDR,
    input  wire [1:0]  HTRANS,
    input  wire [1:0]  S_HREADYOUT,
    input  wire [1:0]  S_HRESP,
    input  wire [31:0] S0_HRDATA,
    input  wire [31:0] S1_HRDATA,
    output wire [1:0]  HSEL,
    output reg         HREADY,
    output reg         HRESP,
    output reg  [31:0] HRDATA
);
    typedef enum logic [1:0] {IDLE_TARGET, SLAVE0, SLAVE1, DEFAULT_TARGET} target_t;
    target_t address_target, data_target;
    reg error_last_cycle;

    always @* begin
        address_target = IDLE_TARGET;
        if (HTRANS[1]) begin
            case (HADDR[5:4])
                2'b00: address_target = SLAVE0;
                2'b01: address_target = SLAVE1;
                default: address_target = DEFAULT_TARGET;
            endcase
        end
    end
    assign HSEL = {address_target == SLAVE1, address_target == SLAVE0};

    always @* begin
        HREADY = 1'b1;
        HRESP = 1'b0;
        HRDATA = 32'b0;
        case (data_target)
            SLAVE0: {HREADY, HRESP, HRDATA} = {S_HREADYOUT[0], S_HRESP[0], S0_HRDATA};
            SLAVE1: {HREADY, HRESP, HRDATA} = {S_HREADYOUT[1], S_HRESP[1], S1_HRDATA};
            DEFAULT_TARGET: begin
                HREADY = error_last_cycle;
                HRESP = 1'b1;
            end
            default: begin end
        endcase
    end

    always @(posedge HCLK) begin
        if (!HRESETn) begin
            data_target <= IDLE_TARGET;
            error_last_cycle <= 1'b0;
        end else if (HREADY) begin
            data_target <= address_target;
            error_last_cycle <= 1'b0;
        end else if (data_target == DEFAULT_TARGET) begin
            error_last_cycle <= 1'b1;
        end
    end
endmodule
