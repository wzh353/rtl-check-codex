`timescale 1ns/1ps
module comma_matrix_tb;
    localparam logic [9:0] K28_5_A = 10'h17c;
    localparam logic [9:0] K28_5_B = 10'h283;
    localparam logic [9:0] DATA_A = 10'h2a6;
    localparam logic [9:0] DATA_B = 10'h156;

    logic clk = 0;
    logic rst_n = 0, rx_valid = 0;
    logic [9:0] rx_raw = 0;
    wire locked, aligned_valid;
    wire [3:0] align_phase;
    wire [9:0] aligned_word;
    logic [49:0] serial_bits;
    integer phases = 0, checks = 0;

    comma_align dut (.*);
    always #5 clk = ~clk;

    task automatic put_word(input integer first_bit, input logic [9:0] word_to_send);
        for (integer i = 0; i < 10; i++)
            serial_bits[first_bit + i] = word_to_send[i];
    endtask

    task automatic check(input string label_text, input logic reset_n, input logic valid, input logic [9:0] raw,
                         input logic want_lock, input logic want_valid, input logic [3:0] offset, input logic [9:0] want_word);
        @(negedge clk);
        rst_n = reset_n;
        rx_valid = valid;
        rx_raw = raw;
        @(posedge clk);
        #1;
        if ({locked, aligned_valid, align_phase, aligned_word} !== {want_lock, want_valid, offset, want_word})
            $fatal(1, "%s expected lock=%b valid=%b offset=%0d word=%h actual lock=%b valid=%b offset=%0d word=%h",
                label_text, want_lock, want_valid, offset, want_word, locked, aligned_valid, align_phase, aligned_word);
        checks++;
    endtask

    task automatic send_chunk(input string label_text, input integer chunk, input logic want_lock,
                              input logic [3:0] offset, input logic [9:0] want_word);
        check(label_text, 1, 1, serial_bits[10*chunk +: 10], want_lock, want_lock, offset, want_word);
    endtask

    task automatic try_phase(input integer offset, input integer polarity);
        logic [9:0] first_comma, second_comma;
        first_comma = polarity == 0 ? K28_5_A : K28_5_B;
        second_comma = polarity == 0 ? K28_5_B : K28_5_A;
        serial_bits = 0;
        put_word(offset, first_comma);
        put_word(offset + 10, second_comma);
        put_word(offset + 20, DATA_A);
        put_word(offset + 30, DATA_B);
        check("Reset matrix case", 0, 1, 10'h3ff, 0, 0, 0, 0);
        send_chunk("Prime adjacent chunks", 0, 0, 0, 0);
        send_chunk("One comma is not enough", 1, 0, 0, 0);
        check("Ignore raw changes on idle", 1, 0, 10'h1ff, 0, 0, 0, 0);
        send_chunk($sformatf("Confirm offset %0d polarity %0d", offset, polarity), 2, 1, 4'(offset), second_comma);
        send_chunk("Reconstruct first payload", 3, 1, 4'(offset), DATA_A);
        check("Hold output while idle", 1, 0, 10'h200, 1, 0, 4'(offset), DATA_A);
        send_chunk("Reconstruct second payload", 4, 1, 4'(offset), DATA_B);
        phases++;
    endtask

    initial begin
        for (integer offset = 0; offset < 10; offset++) begin
            try_phase(offset, 0);
            try_phase(offset, 1);
        end

        serial_bits = 0;
        put_word(1, K28_5_A);
        put_word(17, K28_5_B);
        put_word(27, K28_5_A);
        check("Reset before a phase change", 0, 1, 0, 0, 0, 0, 0);
        send_chunk("Prime phase-change stream", 0, 0, 0, 0);
        send_chunk("First comma at offset one", 1, 0, 0, 0);
        send_chunk("A different offset starts confirmation again", 2, 0, 0, 0);
        send_chunk("Confirm changed offset seven", 3, 1, 7, K28_5_A);

        // These two copies share bit 9, which is zero at either end of K28_5_A.
        serial_bits = 0;
        put_word(0, K28_5_A);
        put_word(9, K28_5_A);
        put_word(19, K28_5_B);
        put_word(29, K28_5_A);
        check("Reset before an ambiguous window", 0, 1, 0, 0, 0, 0, 0);
        send_chunk("Prime ambiguous stream", 0, 0, 0, 0);
        send_chunk("Two matches at offsets zero and nine", 1, 0, 0, 0);
        send_chunk("Ambiguous window must not supply first confirmation", 2, 0, 0, 0);
        send_chunk("Confirm offset nine after two unique matches", 3, 1, 9, K28_5_A);

        serial_bits = 0;
        put_word(2, K28_5_A);
        put_word(12, DATA_B);
        put_word(22, K28_5_B);
        put_word(32, K28_5_A);
        check("Reset before a broken training pair", 0, 1, 0, 0, 0, 0, 0);
        send_chunk("Prime nonconsecutive stream", 0, 0, 0, 0);
        send_chunk("Start confirmation", 1, 0, 0, 0);
        send_chunk("A noncomma window clears confirmation", 2, 0, 0, 0);
        send_chunk("Separated commas must not lock", 3, 0, 0, 0);
        send_chunk("Two new matches on consecutive windows lock", 4, 1, 2, K28_5_A);

        serial_bits = 0;
        put_word(2, K28_5_A);
        put_word(12, K28_5_B);
        put_word(25, K28_5_A);
        put_word(35, K28_5_B);
        check("Reset before tracking", 0, 1, 0, 0, 0, 0, 0);
        send_chunk("Prime tracking stream", 0, 0, 0, 0);
        send_chunk("Observe initial offset two", 1, 0, 0, 0);
        send_chunk("Lock to offset two", 2, 1, 2, K28_5_B);
        send_chunk("Ignore the first off-phase comma when locked", 3, 1, 2, 10'h3e0);
        send_chunk("Ignore another off-phase comma when locked", 4, 1, 2, 10'h01a);

        $display("COMMA_MATRIX_PASS phases=%0d checks=%0d", phases, checks);
        $finish;
    end
endmodule
