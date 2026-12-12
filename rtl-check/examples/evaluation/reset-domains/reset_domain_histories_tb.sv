`timescale 1ns/1ps
module reset_domain_histories_tb;
    reg arst_n=1, aclk=0, bclk=0, a_data=0, b_data=0;
    wire a_reset_n, b_reset_n, a_q, b_q, a_ok;
    reset_domains dut (.*);

    integer history, index, rises_a, rises_b, samples=0;
    reg [1:0] action, held;
    task automatic verify;
        #1;
        if ({a_reset_n,b_reset_n,a_q,b_q,a_ok} !==
            {rises_a>=2,rises_b>=3,held,rises_a>=2})
            $fatal(1,"history=%0d index=%0d counts=%0d/%0d held=%b observed=%b",
                   history,index,rises_a,rises_b,held,{a_reset_n,b_reset_n,a_q,b_q,a_ok});
        samples++;
    endtask
    task automatic reset_pulse;
        arst_n=0;
        rises_a=0; rises_b=0; held=0;
        verify;
        arst_n=1;
        verify;
    endtask

    initial begin
        // Enumerate length-six words over {pulse, rise B, rise A, rise both}.
        // After an edge keep the clock high until the next non-reset action.
        for (history=0; history<4096; history++) begin
            index=-1;
            {aclk,bclk}=0;
            #1;
            reset_pulse;
            for (index=0; index<6; index++) begin
                action=(history>>(2*index))&3;
                if (action==0) reset_pulse;
                else begin
                    {aclk,bclk}=0;
                    {a_data,b_data}={history[0]^index[0],history[2]^index[1]};
                    #1;
                    if (action[1]) begin
                        if (rises_a>=2) held[1]=a_data;
                        rises_a++;
                    end
                    if (action[0]) begin
                        if (rises_b>=3) held[0]=b_data;
                        rises_b++;
                    end
                    {aclk,bclk}=action;
                    verify;
                end
            end
        end
        if (samples!=38912) $fatal(1,"incomplete history enumeration");
        $display("HISTORIES_PASS traces=%0d observations=%0d",history,samples);
        $finish;
    end
endmodule
