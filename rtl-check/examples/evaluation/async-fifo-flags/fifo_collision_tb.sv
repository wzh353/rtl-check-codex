`timescale 1ns/1ps
module fifo_collision_tb;
    reg wclk = 0, rclk = 0, rst_n = 1, wreq = 0, rreq = 0;
    reg [7:0] wdata = 0;
    wire wfull, rempty;
    wire [7:0] rdata;
    async_fifo4 dut(.*);

    bit write_first, read_first, different_history;
    reg [7:0] first_word, expected_word;
    string scenario;
    event request_driven, word_checked;

    task automatic tick(input bit write_edge, input bit read_edge);
        #1; {wclk, rclk} = {write_edge, read_edge};
        #1; {wclk, rclk} = 2'b00;
    endtask

    task automatic reset_fifo;
        wreq = 0; rreq = 0;
        #1; rst_n = 0;
        #1; rst_n = 1;
    endtask

    task automatic write_word(input [7:0] word);
        wreq = 1; wdata = word; tick(1, 0);
    endtask

    task automatic read_and_expect(input [7:0] word);
        rreq = 1; tick(0, 1);
        if (rdata !== word) $fatal(1, "ordered read expected=%02h actual=%02h", word, rdata);
    endtask

    task automatic drive_requests(input bit offer, input bit take, input [7:0] word);
        {wreq, rreq, wdata} = {offer, take, word};
        -> request_driven;
    endtask

    // Each port sees exactly one active edge with both requests high.
    task automatic paired_edges;
        if (write_first) begin
            tick(1, 0); tick(0, 1);
        end else if (read_first) begin
            tick(0, 1); tick(1, 0);
        end else begin
            tick(1, 1);
        end
    endtask

    task automatic check_word(input string label_text, input [7:0] word);
        scenario = label_text; expected_word = word;
        -> word_checked;
        if (rdata !== expected_word)
            $fatal(1, "%s expected=%02h actual=%02h", scenario, expected_word, rdata);
        #1;
    endtask

    initial begin
        write_first = $test$plusargs("WRITE_FIRST");
        read_first = $test$plusargs("READ_FIRST");
        different_history = $test$plusargs("DIFFERENT_HISTORY");
        if (write_first && read_first) $fatal(1, "choose one clock order");

        reset_fifo();
        write_word(8'h11); write_word(8'h12); write_word(8'h13); write_word(8'h14);
        wreq = 0; repeat (3) tick(0, 1);
        if ({wfull, rempty} !== 2'b10) $fatal(1, "full collision requires four available words");
        drive_requests(1, 1, 8'hee);
        paired_edges();
        check_word("full head", 8'h11);
        wreq = 0;
        read_and_expect(8'h12); read_and_expect(8'h13); read_and_expect(8'h14);
        if (rempty !== 1'b1) $fatal(1, "four accepted reads must empty the FIFO");

        // After four reads, the next physical slot contains first_word. The
        // registered read output still holds the fourth word in both histories.
        reset_fifo();
        first_word = different_history ? 8'h31 : 8'ha4;
        write_word(first_word); write_word(8'hb2); write_word(8'hc3); write_word(8'ha4);
        wreq = 0; repeat (3) tick(0, 1);
        read_and_expect(first_word); read_and_expect(8'hb2); read_and_expect(8'hc3); read_and_expect(8'ha4);
        rreq = 0; repeat (3) tick(1, 0);
        if ({wfull, rempty} !== 2'b01) $fatal(1, "empty collision requires an available write slot");
        drive_requests(1, 1, 8'he7);
        paired_edges();
        if (rempty !== 1'b1) $fatal(1, "empty must still block the read");
        check_word("empty hold", 8'ha4);

        wreq = 0; rreq = 0; repeat (3) tick(0, 1);
        if (rempty !== 1'b0) $fatal(1, "new word must become readable");
        drive_requests(0, 1, 8'he7);
        tick(0, 1);
        check_word("accepted read", 8'he7);
        if (rempty !== 1'b1) $fatal(1, "only one new word was accepted");
        $display("COLLISION_PASS write_first=%0d read_first=%0d old_slot=%02h", write_first, read_first, first_word);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
