`timescale 1ns/1ps
module gpio_pad_bus_tb;
    reg [7:0] output_enable,open_drain,tx,peer_enable,peer_data,expected;
    tri [7:0] pad;
    wire [7:0] rx;
    integer drive_index=0,checked=0;
    string scene;
    gpio_pad_bank dut(.*);
    genvar i;
    generate for(i=0;i<8;i=i+1) assign pad[i]=peer_enable[i]?peer_data[i]:1'bz; endgenerate
    task automatic check_bus(input string name, input reg [7:0] oe,od,bits,peer_oe,peer_bits,wanted);
        begin
            #4; scene=name;
            output_enable=oe; open_drain=od; tx=bits; peer_enable=peer_oe; peer_data=peer_bits;
            expected=wanted; drive_index=drive_index+1;
            #2;
            if ({pad,rx} !== {expected,expected})
                $fatal(1,"%s expected=%b pad=%b rx=%b",scene,expected,pad,rx);
            checked=checked+1;
        end
    endtask
    initial begin
        check_bus("Both released",0,0,8'hff,0,0,8'bzzzzzzzz);
        check_bus("Push-pull outputs",8'hff,0,8'ha5,0,0,8'ha5);
        check_bus("Open-drain ones released",8'hff,8'hff,8'ha5,0,0,8'bz0z00z0z);
        check_bus("Peer pulls released pins low",8'hff,8'hff,8'ha5,8'ha5,0,0);
        check_bus("Opposing push-pull drivers",8'hff,0,8'ha5,8'h81,0,8'bx010010x);
        check_bus("Mixed pin modes",8'hf0,8'ha0,8'hff,8'h0f,8'h06,8'bz1z10110);
        check_bus("External data after release",0,8'hff,8'hff,8'hff,8'h69,8'h69);
        #1; $display("BUS_PASS"); $finish;
    end
endmodule
