`timescale 1ns/1ps
module gpio_pad_matrix_tb;
    reg [7:0] output_enable,open_drain,tx,peer_enable,peer_data;
    tri [7:0] pad;
    wire [7:0] rx;
    gpio_pad_bank dut(.*);
    genvar i;
    generate for(i=0;i<8;i=i+1) assign pad[i]=peer_enable[i]?peer_data[i]:1'bz; endgenerate

    // Each selected pin independently receives all eight control combinations
    // and four peer conditions (release, drive 0, drive 1 or drive X).
    task automatic set_pin(input integer p, input reg [4:0] state);
        begin
            {output_enable[p],open_drain[p],tx[p]}=state[4:2];
            peer_enable[p]=(state[1:0]!=0);
            case(state[1:0])
                1: peer_data[p]=0;
                2: peer_data[p]=1;
                default: peer_data[p]=1'bx;
            endcase
        end
    endtask
    function automatic logic resolved(input logic local_drive,peer_drive);
        if(local_drive===1'bz) resolved=peer_drive;
        else if(peer_drive===1'bz || local_drive===peer_drive) resolved=local_drive;
        else resolved=1'bx;
    endfunction
    integer first,a,b,p,rows=0,floating=0,opposed=0;
    logic local_drive,peer_drive;
    reg [7:0] wanted;
    initial begin
        for(first=0;first<8;first=first+1)
            for(a=0;a<32;a=a+1)
                for(b=0;b<32;b=b+1) begin
                    output_enable=8'ha6;open_drain=8'h4b;tx=8'hd2;peer_enable=8'h65;peer_data=8'h3c;
                    set_pin(first,a);set_pin((first+1)%8,b);
                    for(p=0;p<8;p=p+1) begin
                        local_drive=1'bz;
                        if(output_enable[p]) begin
                            if(!open_drain[p]) local_drive=tx[p];
                            else if(!tx[p]) local_drive=0;
                        end
                        peer_drive=peer_enable[p]?peer_data[p]:1'bz;
                        wanted[p]=resolved(local_drive,peer_drive);
                        if(wanted[p]===1'bz) floating=floating+1;
                        if((local_drive===1'b0 && peer_drive===1'b1) ||
                           (local_drive===1'b1 && peer_drive===1'b0)) opposed=opposed+1;
                    end
                    #1;
                    if({pad,rx} !== {wanted,wanted})
                        $fatal(1,"pins %0d/%0d states %0d/%0d expected=%b pad=%b rx=%b",first,(first+1)%8,a,b,wanted,pad,rx);
                    rows=rows+1;
                end
        if(rows!=8192 || floating==0 || opposed==0) $fatal(1,"Incomplete pair matrix");
        $display("GPIO_PIN_MATRIX pairs=8 states_per_pin=32 rows=%0d pins=%0d floating=%0d opposed=%0d",rows,rows*8,floating,opposed);
        $display("MATRIX_PASS"); $finish;
    end
endmodule
