`timescale 1ns/1ps
// This observer reads only the DUT interface. All numerical checks are in Python.
module observe #(parameter integer WIDTH = 8);
    reg clk=0, rst=1, in_valid=0, out_ready=0;
    reg signed [WIDTH-1:0] x_in=0, y_in=0;
    wire in_ready, out_valid, defined_out;
    wire signed [11:0] phase;
    phase_vector #(.WIDTH(WIDTH)) dut(.*);
    always #5 clk=~clk;

    integer src, dest, rc, x, y, seq, stall;
    time accepted, sampled;
    reg signed [11:0] captured;
    reg known;
    task automatic check_hold;
        if(out_valid!==1'b1 || in_ready!==1'b0 ||
           phase!==captured || defined_out!==known)
            $fatal(1, "Output changed at %0d ns on transaction %0d", $time, seq);
    endtask
    initial begin
        src=$fopen("vectors.txt","r");
        dest=$fopen("observed.tsv","w");
        if(src==0 || dest==0) $fatal(1, "Cannot open files");
        $fwrite(dest, "index\taccepted_ns\tsampled_ns\ttransfer_ns\tx\ty\tdefined\tphase_bits\n");
        seq=0;
        repeat(2) @(posedge clk);
        @(negedge clk);
        if(in_ready!==0 || out_valid!==0) $fatal(1, "Bad reset");
        rst=0;
        rc=$fscanf(src,"%d %d\n",x,y);
        while(rc==2) begin
            stall=(seq%16<4)?(seq%16):0;
            out_ready=(stall==0);
            in_valid=1; x_in=x; y_in=y;
            @(posedge clk);
            if(in_ready!==1 || out_valid!==0 || $signed(x_in)!==x || $signed(y_in)!==y)
                $fatal(1, "Input not accepted at %0d ns transaction %0d", $time,seq);
            accepted=$time;
            #1;
            if(in_ready!==0 || out_valid!==0) $fatal(1, "Bad accept %0d",seq);
            @(negedge clk);
            in_valid=0; x_in=~x; y_in=~y;
            repeat(15) begin
                @(posedge clk); #1;
                if(out_valid!==0 || in_ready!==0) $fatal(1,"Premature output or ready %0d",seq);
            end
            @(posedge clk); #1;
            if(out_valid!==1 || in_ready!==0) $fatal(1,"Missing output or early ready %0d",seq);
            sampled=$time; captured=phase; known=defined_out;
            repeat(stall) begin
                @(posedge clk);
                check_hold();
                #1;
                check_hold();
            end
            @(negedge clk);
            out_ready=1;
            @(posedge clk);
            check_hold();
            $fwrite(dest,"%0d\t%0d\t%0d\t%0d\t%0d\t%0d\t%b\t%b\n",seq,accepted,sampled,$time,x,y,defined_out,phase);
            #1;
            if(out_valid!==0 || in_ready!==1) $fatal(1,"Bad transfer %0d",seq);
            @(negedge clk);
            seq=seq+1;
            rc=$fscanf(src,"%d %d\n",x,y);
        end
        if(!$feof(src) || seq==0) $fatal(1,"Malformed stimulus near transaction %0d",seq);
        $fclose(src); $fclose(dest);
        $display("OBSERVED width=%0d rows=%0d", WIDTH, seq);
        $finish;
    end
endmodule
