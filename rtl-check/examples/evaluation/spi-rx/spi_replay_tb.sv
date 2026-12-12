`timescale 1ns/1ps
module spi_replay_tb;
    reg clk=0,rst_n,cs_n,sclk_rise,mosi;
    wire byte_valid; wire [7:0] rx_byte;
    spi_rx dut(.*);
    reg [12:0] vectors[0:11];
    reg [8:0] solver;
    integer total,step,used=0,partial_byte=0,expected_byte=0,first_difference=0,expected_failure=0;
    bit valid=0,partial_aborted=0,just_recovered=0;
    initial begin
        if (!$value$plusargs("STEPS=%d",total) || total<1 || total>12) $fatal(1,"invalid witness length");
        if (!$value$plusargs("FAIL_STEP=%d",expected_failure)) expected_failure=0;
        $readmemb("steps.mem",vectors,0,total-1);
        for(step=1;step<=total;step=step+1) begin
            {rst_n,cs_n,sclk_rise,mosi,solver}=vectors[step-1];
            #5 clk=1;
            if (step==1 && rst_n!==0) $fatal(1,"witness must start with reset");
            if (step>1) begin
                if ({byte_valid,rx_byte}!==solver) $fatal(1,"solver/RTL mismatch at step %0d",step);
                if (!first_difference && {byte_valid,rx_byte}!=={valid,expected_byte[7:0]}) first_difference=step;
            end
            if (step==total) begin
                if ($test$plusargs("ORDINARY") && (!byte_valid || rx_byte!==8'h96)) $fatal(1,"ordinary cover absent");
                if ($test$plusargs("RESUMED") && (!just_recovered || !byte_valid || rx_byte!==8'h69)) $fatal(1,"abort recovery cover absent");
                $display("SPI_REPLAY step=%0d ns=%0d valid=%b word=%02h first_difference=%0d",step,$time,byte_valid,rx_byte,first_difference);
            end
            valid=0; just_recovered=0;
            if (!rst_n) begin used=0; partial_byte=0; expected_byte=0; partial_aborted=0; end
            else if (cs_n) begin if (used!=0) partial_aborted=1; used=0; partial_byte=0; end
            else if (sclk_rise) begin
                partial_byte=2*partial_byte+mosi; used=used+1;
                if (used==8) begin
                    expected_byte=partial_byte; valid=1; just_recovered=partial_aborted; partial_aborted=0;
                    used=0; partial_byte=0;
                end
            end
            #5 clk=0;
        end
        if (first_difference!=expected_failure) $fatal(1,"expected first violation at %0d, got %0d",expected_failure,first_difference);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
