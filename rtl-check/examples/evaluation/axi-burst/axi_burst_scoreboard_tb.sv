`timescale 1ns/1ps
module axi_burst_scoreboard_tb #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 3
);
    reg clk = 0, rst_n = 0;
    reg req_valid = 0, arready = 0;
    reg [31:0] req_addr = 0;
    reg [15:0] req_bytes = 0;
    wire req_ready, req_rejected, arvalid;
    wire [31:0] araddr;
    wire [7:0] arlen;
    wire [2:0] arsize;
    wire [1:0] arburst;
    wire [12:0] ar_payload_bytes;
    int descriptors = 0, transfers = 0, comparisons = 0;

    axi_read_burst_splitter #(.DATA_BYTES(DATA_BYTES), .MAX_BURST_BEATS(MAX_BURST_BEATS)) dut(.*);
    always #5 clk = ~clk;

    task automatic compare_address(
        input accept, input [31:0] first, input [7:0] len, input [12:0] useful_bytes
    );
        @(negedge clk);
        req_valid = 0;
        arready = accept;
        @(posedge clk);
        if ({arvalid, req_ready, req_rejected, araddr, arlen, arsize, arburst, ar_payload_bytes} !==
            {1'b1, 1'b0, 1'b0, first, len, 3'($clog2(DATA_BYTES)), 2'b01, useful_bytes})
            $fatal(1, "Scoreboard ready=%0b expected addr=%08h len=%0d bytes=%0d actual addr=%08h len=%0d bytes=%0d",
                   accept, first, len, useful_bytes, araddr, arlen, ar_payload_bytes);
        comparisons = comparisons + 1;
    endtask

    task automatic exercise(input [31:0] start, input int length);
        longint unsigned cursor, last_byte, beat_start;
        int remaining, issued, beat_bytes, current_beats;
        bit reject;
        cursor = {32'd0, start};
        last_byte = cursor + 64'(length) - 1;
        reject = length > 0 && last_byte > 64'hffffffff;
        @(negedge clk);
        req_valid = 1;
        req_addr = start;
        req_bytes = 16'(length);
        arready = 0;
        @(posedge clk);
        if ({req_ready, req_rejected, arvalid} !== {1'b1, reject, 1'b0})
            $fatal(1, "Scoreboard descriptor=%08h bytes=%0d expected rejected=%0b actual %b/%b/%b",
                   start, length, reject, req_ready, req_rejected, arvalid);
        remaining = reject ? 0 : length;
        while (remaining > 0) begin
            issued = 0;
            current_beats = 0;
            beat_start = cursor;
            while (issued < remaining && current_beats < MAX_BURST_BEATS &&
                   (beat_start >> 12) == (cursor >> 12)) begin
                beat_bytes = DATA_BYTES - int'(beat_start % 64'(DATA_BYTES));
                if (issued + beat_bytes > remaining)
                    beat_bytes = remaining - issued;
                issued = issued + beat_bytes;
                beat_start = beat_start + 64'(beat_bytes);
                current_beats = current_beats + 1;
            end
            if (transfers % 3 == 0)
                compare_address(0, cursor[31:0], 8'(current_beats - 1), 13'(issued));
            compare_address(1, cursor[31:0], 8'(current_beats - 1), 13'(issued));
            transfers = transfers + 1;
            remaining = remaining - issued;
            cursor = cursor + 64'(issued);
        end
        @(negedge clk);
        req_valid = 0;
        arready = 1;
        @(posedge clk);
        if ({req_ready, arvalid} !== 2'b10)
            $fatal(1, "Scoreboard descriptor=%08h bytes=%0d emitted extra data or did not rearm", start, length);
        descriptors = descriptors + 1;
    endtask

    initial begin
        @(posedge clk);
        #1 rst_n = 1;
        exercise(32'h00002103, DATA_BYTES * MAX_BURST_BEATS + 5);
        for (int delta = 1; delta <= 6; delta++) begin
            exercise(32'h00003000 - 32'(delta), 2 * DATA_BYTES + delta);
            exercise(32'h00003780 + 32'(delta), DATA_BYTES * MAX_BURST_BEATS + 3 * DATA_BYTES + delta);
        end
        exercise(32'h00004000, 4096);
        exercise(32'h00003ffd, 65535);
        exercise(32'hffffff81, 127);
        exercise(32'hffffff81, 128);
        exercise(32'hffffffff, 1);
        exercise(32'hffffffff, 0);
        $display("AXI_BURST_SCOREBOARD_PASS bytes=%0d max=%0d descriptors=%0d transfers=%0d comparisons=%0d",
                 DATA_BYTES, MAX_BURST_BEATS, descriptors, transfers, comparisons);
        $finish;
    end
endmodule
