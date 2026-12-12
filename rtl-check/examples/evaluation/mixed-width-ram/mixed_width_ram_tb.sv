`timescale 1ns/1ps
module mixed_width_ram_tb;
    reg clk = 0;
    reg wr_en = 0, rd_en = 0;
    reg [7:0] wr_byte = 0, wr_data = 0;
    reg [5:0] rd_word = 0;
    wire [31:0] rd_data;
    reg [31:0] expected;
    integer driven = 0, checked = 0;
    string scene;

    mixed_width_ram dut(.*);
    always #5 clk = ~clk;

    task automatic drive(input wr, input [7:0] byte_addr, data, input rd, input [5:0] word_addr);
        @(negedge clk);
        wr_en = wr;
        wr_byte = byte_addr;
        wr_data = data;
        rd_en = rd;
        rd_word = word_addr;
    endtask

    task automatic check_word(
        input string name,
        input wr, input [7:0] byte_addr, data,
        input rd, input [5:0] word_addr,
        input [31:0] wanted
    );
        drive(wr, byte_addr, data, rd, word_addr);
        scene = name;
        expected = wanted;
        driven = driven + 1;
        @(posedge clk);
        #1;
        if (rd_data !== expected)
            $fatal(1, "%s wr_byte=%02h rd_word=%02h expected=%08h actual=%08h",
                   scene, wr_byte, rd_word, expected, rd_data);
        checked = checked + 1;
    endtask

    initial begin
        drive(1, 8'h04, 8'h11, 0, 0);
        drive(1, 8'h05, 8'h22, 0, 0);
        drive(1, 8'h06, 8'h33, 0, 0);
        drive(1, 8'h07, 8'h44, 0, 0);
        check_word("Little-endian read", 0, 0, 0, 1, 6'h01, 32'h44332211);
        check_word("Alias forwards byte lane 2", 1, 8'h06, 8'ha5, 1, 6'h01, 32'h44a52211);
        check_word("Read disable holds prior output", 1, 8'h05, 8'hb6, 0, 6'h01, 32'h44a52211);
        check_word("Later read sees committed byte", 0, 8'h07, 8'hff, 1, 6'h01, 32'h44a5b611);
        check_word("Raw address equality is not an alias", 1, 8'h01, 8'hf2, 1, 6'h01, 32'h44a5b611);
        check_word("Alias forwards byte lane 0", 1, 8'h04, 8'hf0, 1, 6'h01, 32'h44a5b6f0);
        check_word("Alias forwards byte lane 3", 1, 8'h07, 8'h3a, 1, 6'h01, 32'h3aa5b6f0);
        check_word("Alias forwards byte lane 1", 1, 8'h05, 8'h1b, 1, 6'h01, 32'h3aa51bf0);
        drive(1, 8'hfc, 8'h78, 0, 0);
        drive(1, 8'hfd, 8'h56, 0, 0);
        drive(1, 8'hfe, 8'h34, 0, 0);
        drive(1, 8'hff, 8'h12, 0, 0);
        check_word("Last word and highest byte alias", 1, 8'hff, 8'he9, 1, 6'h3f, 32'he9345678);
        check_word("Read after last-word write", 0, 0, 0, 1, 6'h3f, 32'he9345678);
        #1;
        $display("MIXED_WIDTH_PASS samples=%0d", checked);
        $finish;
    end
endmodule
