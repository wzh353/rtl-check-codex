`timescale 1ns/1ps
module edges_tb #(parameter integer EXTRA_FRAMES=12);
    reg clk=0, valid=0;
    reg [1:0] rising_data=0, falling_data=0;
    wire [1:0] tx;
    ddr_tx dut(.*);
    always #5 clk=~clk;
    reg [3:0] previous_pair=0, older_pair=0;
    reg [15:0] sequence_state;
    integer frame_index=0, compared=0, seed, i;
    task automatic frame(input reg enable, input reg [1:0] r, f);
        reg [3:0] expected_pair;
        valid=enable; rising_data=r; falling_data=f;
        expected_pair=older_pair; older_pair=previous_pair; previous_pair=enable ? {f,r} : 0;
        @(posedge clk); #1;
        if (frame_index>=2) begin
            if (tx !== expected_pair[1:0])
                $fatal(1,"Rising half frame=%0d expected=%b actual=%b",frame_index,expected_pair[1:0],tx);
            compared=compared+1;
        end
        valid=!enable; rising_data=~r; falling_data=~f;
        @(negedge clk); #1;
        if (frame_index>=2) begin
            if (tx !== expected_pair[3:2])
                $fatal(1,"Falling half frame=%0d expected=%b actual=%b",frame_index,expected_pair[3:2],tx);
            compared=compared+1;
        end
        frame_index=frame_index+1;
    endtask
    initial begin
        if (!$value$plusargs("DDR_SEED=%d",seed)) seed=37;
        sequence_state=seed[15:0]; #2;
        frame(1,2'b01,2'b10);
        frame(1,2'b11,2'b00);
        frame(0,2'b10,2'b11);
        frame(1,2'b00,2'b01);
        for(i=0;i<EXTRA_FRAMES;i=i+1) begin
            sequence_state=sequence_state*16'd25173+16'd13849;
            frame(sequence_state[4],sequence_state[1:0],sequence_state[3:2]);
        end
        frame(0,0,0); frame(0,0,0);
        if(compared!=2*(EXTRA_FRAMES+4)) $fatal(1,"Incomplete half-edge sweep");
        $display("DDR_EDGES seed=%0d extra=%0d compared=%0d",seed,EXTRA_FRAMES,compared);
        $display("EDGES_PASS");$finish;
    end
endmodule
