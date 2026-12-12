    function automatic [31:0] reference_fcs(input integer length,input logic [7:0] seed);
        logic [31:0] state;
        logic [7:0] data;
        state=32'hffffffff;
        for (integer i=0;i<length;i++) begin
            data=seed+8'(i);
            for (integer bit_index=0;bit_index<8;bit_index++)
                state={state[30:0],1'b0} ^ (32'h04c11db7 & {32{state[31]^data[bit_index]}});
        end
        for (integer i=0;i<32;i++) reference_fcs[i]=~state[31-i];
    endfunction
