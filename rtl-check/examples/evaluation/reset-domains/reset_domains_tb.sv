`timescale 1ns/1ps
module reset_domains_tb;
    reg arst_n=1, aclk=0, bclk=0, a_data=0, b_data=0;
    wire a_reset_n, b_reset_n, a_q, b_q, a_ok;
    reset_domains dut (.*);

    event drove, checked;
    reg [3:0] expected;
    string scene;
    integer samples=0;
    task automatic step(input [4:0] drive, input [3:0] want, input string label_text);
        #4;
        // Keep the release and data inputs stable across every rising edge.
        if (((drive[3] && !aclk) || (drive[2] && !bclk)) &&
            ({drive[4],drive[1:0]} !== {arst_n,a_data,b_data}))
            $fatal(1,"stimulus changed on a rising edge");
        scene=label_text;
        {arst_n,aclk,bclk,a_data,b_data}=drive;
        -> drove;
        #1;
        expected=want;
        -> checked;
        if ({a_reset_n,b_reset_n,a_q,b_q,a_ok} !== {expected,expected[3]})
            $fatal(1,"%s expected=%b actual=%b",scene,{expected,expected[3]},
                   {a_reset_n,b_reset_n,a_q,b_q,a_ok});
        samples++;
    endtask

    initial begin
        // Drive: raw reset, A/B clock levels, A/B data. Check: local resets, Qs.
        step(5'b0_00_11,4'b00_00,"asynchronous assertion");
        step(5'b0_11_11,4'b00_00,"both clocks in reset");
        step(5'b0_00_11,4'b00_00,"both fall in reset");
        step(5'b1_00_11,4'b00_00,"raw release clocks stopped low");
        step(5'b1_10_11,4'b00_00,"A1 B stopped");
        step(5'b1_00_11,4'b00_00,"A falls after A1");
        step(5'b1_10_11,4'b10_00,"A2 release without capture");
        step(5'b1_00_11,4'b10_00,"A falls after release");
        step(5'b1_10_11,4'b10_10,"A3 first capture");
        step(5'b1_11_11,4'b10_10,"B1 A stopped high");
        step(5'b1_10_11,4'b10_10,"B falls after B1");
        step(5'b1_11_11,4'b10_10,"B2 A stopped high");
        step(5'b1_10_11,4'b10_10,"B falls after B2");
        step(5'b1_11_11,4'b11_10,"B3 release without capture");
        step(5'b1_10_11,4'b11_10,"B falls after release");
        step(5'b1_11_11,4'b11_11,"B4 first capture");
        step(5'b0_11_11,4'b00_00,"off-clock assertion while both high");
        step(5'b1_11_11,4'b00_00,"raw release clocks stopped high");
        step(5'b1_00_11,4'b00_00,"fall before restart");
        step(5'b1_11_11,4'b00_00,"restart A1 B1");
        step(5'b1_00_11,4'b00_00,"both fall after restart");
        step(5'b1_11_11,4'b10_00,"restart A2 B2");
        step(5'b1_00_11,4'b10_00,"pause before B release");
        step(5'b0_00_11,4'b00_00,"restart interrupted before B3");
        step(5'b1_00_11,4'b00_00,"second low-clock release");
        step(5'b1_01_11,4'b00_00,"fresh B1 A stopped");
        step(5'b1_00_11,4'b00_00,"fresh B falls");
        step(5'b1_11_11,4'b00_00,"fresh A1 B2");
        step(5'b1_00_11,4'b00_00,"fall before joint release");
        step(5'b1_11_11,4'b11_00,"local releases coincide");
        step(5'b1_00_11,4'b11_00,"fall before joint capture");
        step(5'b1_11_11,4'b11_11,"joint first capture");
        step(5'b1_00_01,4'b11_11,"data changes on falling edge");
        step(5'b1_11_01,4'b11_01,"capture distinct values");
        #1;
        if (samples!=34) $fatal(1,"missing observations");
        $display("DOMAINS_PASS samples=%0d",samples);
        $finish;
    end
endmodule
