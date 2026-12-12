module hamming_formal(input wire clk,rst_n,in_valid,input wire [3:0] message,
    input wire [1:0] errors,input wire [2:0] first_bit,second_bit,
    output wire out_valid,corrected,uncorrectable,output wire [3:0] data);
    wire p1=message[3]^message[2]^message[0];
    wire p2=message[3]^message[1]^message[0];
    wire p4=message[2]^message[1]^message[0];
    wire [6:0] body={p1,p2,message[3],p4,message[2:0]};
    wire [7:0] clean={body,^body};
    wire [7:0] flip_a=errors!=0 ? 8'h01<<first_bit : 0;
    wire [7:0] flip_b=errors==2 ? 8'h01<<second_bit : 0;
    wire [7:0] codeword=clean^flip_a^flip_b;
    hamming84_rx dut(.*);

    reg seen=0,have_data=0;
    reg expected_valid,expected_corrected,expected_uncorrectable;
    reg [3:0] expected_data;
    always @(posedge clk) begin
        if (!seen) initial_reset: assume(!rst_n);
        error_budget: assume(errors!=3);
        if (errors==2) distinct_bits: assume(first_bit!=second_bit);
        if (seen) begin
            output_flags: assert({out_valid,corrected,uncorrectable} ==
                                 {expected_valid,expected_corrected,expected_uncorrectable});
            if (have_data) payload_or_hold: assert(data==expected_data);
            parity_bit_only: cover(out_valid && corrected && $past(rst_n && in_valid && errors==1 && first_bit==0) && data==4'ha);
            double_then_clean: cover($past(out_valid && uncorrectable) &&
                                     out_valid && !corrected && !uncorrectable && data==4'h5);
        end
        seen<=1;
        expected_valid<=rst_n && in_valid;
        expected_corrected<=rst_n && in_valid && errors==1;
        expected_uncorrectable<=rst_n && in_valid && errors==2;
        if (rst_n && in_valid) begin
            have_data<=1;
            expected_data<=errors==2 ? 0 : message;
        end
    end
endmodule
