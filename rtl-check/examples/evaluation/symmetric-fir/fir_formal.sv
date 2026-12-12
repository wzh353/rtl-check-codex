module fir_formal(input wire clk,rst,in_valid,out_ready,
                  input wire signed [3:0] in_sample,
                  output wire in_ready,out_valid,output wire signed [3:0] out_sample);
    symmetric_fir #(.WIDTH(4)) dut(.*);
    reg started=0, a_valid,b_valid, held;
    reg signed [3:0] z1,z2,z3,z4,a,b,previous;
    wire accept_space=!rst && (!a_valid || !b_valid || out_ready);
    wire signed [9:0] raw=-in_sample + 4*z1 + 10*z2 + 4*z3 - z4;
    wire [9:0] magnitude=raw<0 ? -raw : raw;
    wire [9:0] rounded=(magnitude + 10'd7 + magnitude[4]) >> 4;
    wire [3:0] clipped=raw<0 ? (rounded>8 ? 4'h8 : -rounded[3:0])
                             : (rounded>7 ? 4'h7 : rounded[3:0]);
    always @(posedge clk) begin
        started<=1;
        held<=!rst && out_valid && !out_ready;
        previous<=out_sample;
        if (rst) begin
            z1<=0; z2<=0; z3<=0; z4<=0;
            a_valid<=0; b_valid<=0;
        end else begin
            if (!b_valid || out_ready) begin b_valid<=a_valid; b<=a; end
            if (accept_space) a_valid<=in_valid;
            if (in_valid && accept_space) begin
                a<=clipped;
                z4<=z3; z3<=z2; z2<=z1; z1<=in_sample;
            end
        end
    end
    always @* begin
        if (!started) assume(rst);
        if (started) begin
            input_capacity: assert (in_ready==accept_space);
            correct_valid: assert (out_valid==b_valid);
            if (b_valid) correct_sample: assert (out_sample==b);
            if (held) preserve_word: assert (out_valid && out_sample==previous);
            negative_tie: cover (in_valid && accept_space && raw== -8 && clipped==0);
            positive_clip: cover (in_valid && accept_space && raw>120);
            negative_clip: cover (in_valid && accept_space && raw< -136);
            replace_full: cover (!rst && held && out_ready && in_valid && a_valid && b_valid && in_ready);
            flush_full: cover (rst && a_valid && b_valid);
        end
    end
endmodule
