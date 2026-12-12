module request_to_apb (
    input  logic        clk, rst_n,
    input  logic        req_valid,
    output logic        req_ready,
    input  logic        req_write,
    input  logic [7:0]  req_addr,
    input  logic [31:0] req_wdata,
    output logic        resp_valid,
    input  logic        resp_ready,
    output logic        resp_error,
    output logic [31:0] resp_data,
    output logic        psel, penable, pwrite,
    output logic [7:0]  paddr,
    output logic [31:0] pwdata,
    input  logic        pready, pslverr,
    input  logic [31:0] prdata
);
    typedef enum logic [1:0] { IDLE, SETUP, ACCESS, RESPONSE } state_t;
    state_t state;
    logic write_q;
    logic [7:0] addr_q;
    logic [31:0] wdata_q, data_q;

    assign req_ready = state == IDLE;
    assign resp_valid = state == RESPONSE;
    assign resp_data = data_q;
    assign psel = state == SETUP || state == ACCESS;
    assign penable = state == ACCESS;
    assign pwrite = write_q;
    assign paddr = addr_q;
    assign pwdata = wdata_q;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            write_q <= 1'b0;
            addr_q <= '0;
            wdata_q <= '0;
            data_q <= '0;
            resp_error <= 1'b0;
        end else begin
            case (state)
                IDLE: if (req_valid) begin
                    write_q <= req_write;
                    addr_q <= req_addr;
                    wdata_q <= req_wdata;
                    state <= SETUP;
                end
                SETUP: state <= ACCESS;
                ACCESS: if (pready) begin
                    data_q <= write_q ? 32'b0 : prdata;
                    resp_error <= pslverr;
                    state <= RESPONSE;
                end
                RESPONSE: if (resp_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
