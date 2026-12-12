module gpio_pad_bank #(parameter WIDTH=8) (
    input wire [WIDTH-1:0] output_enable, open_drain, tx,
    inout wire [WIDTH-1:0] pad,
    output wire [WIDTH-1:0] rx
);
    genvar lane;
    generate for (lane=0; lane<WIDTH; lane=lane+1) begin : pins
        wire drive = output_enable[lane] && !(open_drain[lane] && tx[lane]);
        assign pad[lane] = drive ? tx[lane] : 1'bz;
        assign rx[lane] = pad[lane];
    end endgenerate
endmodule
