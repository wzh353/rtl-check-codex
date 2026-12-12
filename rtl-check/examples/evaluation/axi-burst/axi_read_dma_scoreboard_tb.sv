`timescale 1ns/1ps
module axi_read_dma_scoreboard_tb #(
    parameter integer DATA_BYTES = 4,
    parameter integer MAX_BURST_BEATS = 3
);
    localparam integer DATA_BITS = DATA_BYTES * 8;
    localparam integer ARSIZE = $clog2(DATA_BYTES);
    reg clk = 0, rst_n = 0;
    reg req_valid = 0, arready = 0, rvalid = 0, rlast = 0, m_ready = 0, status_ready = 0;
    reg [31:0] req_addr = 0;
    reg [15:0] req_bytes = 0;
    reg [DATA_BITS-1:0] rdata = 0;
    reg [1:0] rresp = 0;
    wire req_ready, arvalid, rready, m_valid, m_last, status_valid;
    wire [31:0] araddr;
    wire [7:0] arlen;
    wire [2:0] arsize;
    wire [1:0] arburst, status_code, status_resp;
    wire [DATA_BITS-1:0] m_data;
    wire [DATA_BYTES-1:0] m_keep;

    axi_read_dma #(.DATA_BYTES(DATA_BYTES), .MAX_BURST_BEATS(MAX_BURST_BEATS)) dut(.*);
    always #5 clk = ~clk;

    int cycle = 0, age, error_mode = 0;
    int job_bytes, received_bytes, streamed_bytes;
    int jobs = 0, ar_transfers = 0, r_transfers = 0, axis_transfers = 0, delivered_bytes = 0, r_stalls = 0;
    int source_beats = 0, maximum_bursts = 0;
    bit job_active = 0, r_stalled = 0, ar_stalled = 0, m_stalled = 0, status_stalled = 0;
    longint unsigned job_start, job_end, next_address, source_addr, first_error_addr;
    reg [1:0] expected_code, expected_resp;
    reg [44:0] held_ar;
    reg [DATA_BITS+DATA_BYTES:0] held_stream;
    reg [3:0] held_status;

    function automatic [7:0] memory_byte(input [31:0] address);
        if (address == 32'h00002000)
            memory_byte = 8'b10xz0110;
        else
            memory_byte = address[7:0] ^ {address[11:8], address[19:16]} ^ address[31:24] ^ 8'h5a;
    endfunction

    function automatic [1:0] response_at(input longint unsigned aligned);
        if (error_mode != 0 && aligned == first_error_addr)
            response_at = 2'd2;
        else if (error_mode == 2 && aligned == first_error_addr + 64'(DATA_BYTES))
            response_at = 2'd3;
        else
            response_at = 0;
    endfunction

    always @(negedge clk) begin
        arready = rst_n && cycle % 5 != 2;
        m_ready = rst_n && job_active && age > 22 && cycle % 6 < 4;
        status_ready = rst_n && cycle % 4 == 0;
        if (!rst_n || source_beats == 0) begin
            rvalid = 0;
            rlast = 0;
        end else if (!r_stalled) begin
            rvalid = cycle % 7 != 4;
            rlast = source_beats == 1;
            rresp = response_at(source_addr);
            for (int lane = 0; lane < DATA_BYTES; lane++)
                rdata[8*lane +:8] = memory_byte(32'(source_addr + 64'(lane)));
        end
    end

    always @(posedge clk) begin : observe_edges
        longint unsigned aligned, bus_end, useful_end, useful_start, byte_address;
        int burst_length, word_count;
        reg [DATA_BYTES-1:0] expected_keep;
        reg [7:0] expected_byte;
        if (rst_n) begin
            cycle = cycle + 1;
            if (job_active)
                age = age + 1;
            if (ar_stalled && (!arvalid || {araddr, arlen, arsize, arburst} !== held_ar))
                $fatal(1, "Scoreboard observed a changed stalled AR offer");
            if (m_stalled && (!m_valid || {m_data, m_keep, m_last} !== held_stream))
                $fatal(1, "Scoreboard observed a changed stalled stream offer");
            if (status_stalled && (!status_valid || {status_code, status_resp} !== held_status))
                $fatal(1, "Scoreboard observed a changed stalled completion");

            if (status_valid) begin
                if (!job_active || streamed_bytes != job_bytes || source_beats != 0)
                    $fatal(1, "Scoreboard completion preceded the last stream transfer");
                if ({status_code, status_resp} !== {expected_code, expected_resp})
                    $fatal(1, "Scoreboard expected completion %d/%d but saw %d/%d",
                           expected_code, expected_resp, status_code, status_resp);
                if (status_ready) begin
                    job_active = 0;
                    jobs = jobs + 1;
                end
            end
            if (req_valid && req_ready) begin
                if (job_active) $fatal(1, "Scoreboard accepted two simultaneous descriptors");
                job_active = 1;
                age = 0;
                received_bytes = 0;
                streamed_bytes = 0;
                job_start = {32'd0, req_addr};
                next_address = job_start;
                job_end = job_start + {48'd0, req_bytes};
                first_error_addr = job_start - job_start % 64'(DATA_BYTES);
                expected_code = job_end > 64'h100000000 ? 2'd2 : error_mode != 0 ? 2'd1 : 2'd0;
                expected_resp = expected_code == 1 ? 2'd2 : 2'd0;
                job_bytes = expected_code == 2 ? 0 : int'(req_bytes);
            end
            if (arvalid && arready) begin
                aligned = {32'd0, araddr};
                aligned = aligned - aligned % 64'(DATA_BYTES);
                burst_length = int'(arlen) + 1;
                bus_end = aligned + 64'(burst_length * DATA_BYTES);
                useful_end = bus_end <= job_end ? bus_end : job_end;
                if (!job_active || job_bytes == 0 || source_beats != 0 || {32'd0, araddr} != next_address ||
                    arsize !== 3'(ARSIZE) || arburst !== 2'b01 || burst_length > MAX_BURST_BEATS ||
                    ((bus_end - 1) >> 12) != ({32'd0, araddr} >> 12) || useful_end <= next_address ||
                    (useful_end < job_end && bus_end[11:0] != 0 && burst_length != MAX_BURST_BEATS) ||
                    (burst_length > 1 && useful_end <= bus_end - 64'(DATA_BYTES)))
                    $fatal(1, "Scoreboard invalid AR addr=%08h len=%0d expected cursor=%08h",
                           araddr, arlen, next_address[31:0]);
                next_address = useful_end;
                source_addr = aligned;
                source_beats = burst_length;
                if (burst_length == 256)
                    maximum_bursts = maximum_bursts + 1;
                ar_transfers = ar_transfers + 1;
            end
            if (rvalid && !rready && source_beats != 0 && received_bytes == streamed_bytes)
                $fatal(1, "Scoreboard RREADY stalled on an empty byte buffer with %0d beats left", source_beats);
            if (rvalid && rready) begin
                if (source_beats == 0) $fatal(1, "Scoreboard saw an unsolicited R handshake");
                useful_start = source_addr >= job_start ? source_addr : job_start;
                useful_end = source_addr + 64'(DATA_BYTES);
                useful_end = useful_end <= job_end ? useful_end : job_end;
                received_bytes = received_bytes + int'(useful_end - useful_start);
                source_addr = source_addr + 64'(DATA_BYTES);
                source_beats = source_beats - 1;
                r_transfers = r_transfers + 1;
            end
            if (m_valid && m_ready) begin
                word_count = job_bytes - streamed_bytes;
                if (word_count > DATA_BYTES) word_count = DATA_BYTES;
                if (!job_active || word_count <= 0 || streamed_bytes + word_count > received_bytes)
                    $fatal(1, "Scoreboard saw an early or extra stream transfer");
                for (int lane = 0; lane < DATA_BYTES; lane++) begin
                    expected_keep[lane] = lane < word_count;
                    if (lane < word_count) begin
                        byte_address = job_start + 64'(streamed_bytes + lane);
                        aligned = byte_address - byte_address % 64'(DATA_BYTES);
                        expected_byte = response_at(aligned) == 0 ? memory_byte(byte_address[31:0]) : 8'd0;
                        if (m_data[8*lane +:8] !== expected_byte)
                            $fatal(1, "Scoreboard byte addr=%08h expected=%b actual=%b",
                                   byte_address[31:0], expected_byte, m_data[8*lane +:8]);
                    end
                end
                if (m_keep !== expected_keep || m_last !== (streamed_bytes + word_count == job_bytes))
                    $fatal(1, "Scoreboard frame boundary differs keep=%h last=%b", m_keep, m_last);
                streamed_bytes = streamed_bytes + word_count;
                delivered_bytes = delivered_bytes + word_count;
                axis_transfers = axis_transfers + 1;
            end
            if (job_active && received_bytes - streamed_bytes > 2 * DATA_BYTES)
                $fatal(1, "Scoreboard accepted %0d outstanding bytes beyond capacity %0d",
                       received_bytes - streamed_bytes, 2 * DATA_BYTES);

            r_stalled = rvalid && !rready;
            if (r_stalled) r_stalls = r_stalls + 1;
            ar_stalled = arvalid && !arready;
            m_stalled = m_valid && !m_ready;
            status_stalled = status_valid && !status_ready;
            held_ar = {araddr, arlen, arsize, arburst};
            held_stream = {m_data, m_keep, m_last};
            held_status = {status_code, status_resp};
        end
    end

    task automatic exercise(input [31:0] addr, input int bytes, input int errors);
        @(negedge clk);
        req_valid = 1;
        req_addr = addr;
        req_bytes = 16'(bytes);
        error_mode = errors;
        do @(posedge clk); while (!req_ready);
        @(negedge clk);
        req_valid = 0;
        do @(posedge clk); while (!(status_valid && status_ready));
    endtask

    initial begin
        @(posedge clk);
        #1 rst_n = 1;
        exercise(32'h00001ff5, 37, 0);
        for (int delta = 1; delta <= 8; delta++) begin
            exercise(32'h00002ff8 + 32'(delta), 15 + 13*delta, delta % 3);
            exercise(32'h00004480 + 32'(delta), 11 + delta, 0);
        end
        exercise(32'h00005403, 1029, 0);
        exercise(32'hfffffff9, 7, 0);
        exercise(32'hffffffff, 2, 0);
        exercise(32'h00003000, 0, 0);
        @(negedge clk);
        if (r_stalls == 0 || delivered_bytes != 1785 || jobs != 21 ||
            (MAX_BURST_BEATS == 256 && maximum_bursts == 0))
            $fatal(1, "Scoreboard did not exercise the expected backpressure and descriptors");
        $display("DMA_SCOREBOARD_PASS width=%0d max=%0d jobs=%0d bytes=%0d ar=%0d r=%0d stream=%0d r_stalls=%0d max256=%0d",
                 DATA_BYTES, MAX_BURST_BEATS, jobs, delivered_bytes, ar_transfers, r_transfers, axis_transfers,
                 r_stalls, maximum_bursts);
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "Scoreboard timed out waiting for a DMA completion");
    end
endmodule
