`timescale 1ns/1ps
module mixed_width_ram_sweep_tb;
    reg clk = 0;
    reg wr_en = 0, rd_en = 0;
    reg [7:0] wr_byte = 0, wr_data = 0;
    reg [5:0] rd_word = 0;
    wire [31:0] rd_data;
    reg [7:0] reference_bytes [0:255];
    reg [31:0] reference_output;
    bit output_defined = 0;
    int comparisons = 0;

    mixed_width_ram dut(.*);
    always #5 clk = ~clk;

    task automatic step(input wr, input [7:0] address, data, input rd, input [5:0] word_index);
        int start;
        @(negedge clk);
        wr_en = wr;
        wr_byte = address;
        wr_data = data;
        rd_en = rd;
        rd_word = word_index;
        @(posedge clk);
        if (wr)
            reference_bytes[address] = data;
        if (rd) begin
            start = 4 * int'(word_index);
            for (int lane = 0; lane < 4; lane++)
                reference_output[8*lane +: 8] = reference_bytes[start + lane];
            output_defined = 1;
        end
        #1;
        if (output_defined) begin
            if (rd_data !== reference_output)
                $fatal(1, "Sweep wr=%0b rd=%0b byte=%02h word=%02h expected=%08h actual=%08h",
                       wr, rd, address, word_index, reference_output, rd_data);
            comparisons = comparisons + 1;
        end
    endtask

    initial begin
        for (int address = 0; address < 256; address++)
            step(1, address[7:0], 8'(109 * address + 7), 0, 0);
        for (int word_index = 0; word_index < 64; word_index++)
            step(0, 0, 0, 1, word_index[5:0]);
        for (int address = 0; address < 256; address++) begin
            step(1, address[7:0], address[7:0] ^ 8'h53, 1, 6'(address / 4));
            step(1, address[7:0], address[7:0] ^ 8'h62, 0, 6'(address / 4));
            step(1, address[7:0] ^ 8'h80, address[7:0] ^ 8'h31, 1, 6'(address / 4));
            step(0, address[7:0], 8'hff, 1, 6'(address / 4));
        end
        $display("MIXED_WIDTH_SWEEP_PASS comparisons=%0d", comparisons);
        $finish;
    end
endmodule
