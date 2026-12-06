`timescale 1ns/1ps

// Byte-boundary transport regression using the real NPU and supplied vectors.
// Run from rtl so the reference and model memory paths resolve naturally.
module tb_npu_transport;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    reg [7:0] rx_byte = 0;
    reg rx_valid = 0, rx_error = 0;
    wire bpm_byte_valid, bpm_parser_clear;
    wire [15:0] cnn_id;
    wire [3:0] cnn_status;
    wire cnn_class;
    wire signed [20:0] cnn_normal, cnn_afib;
    reg signed [7:0] samples [0:6399];
    reg signed [20:0] scores [0:19];
    integer start_count = 0, write_count = 0, bpm_count = 0;
    integer frame, i, cycles, saved_writes, saved_bpm, saved_starts;
    reg [15:0] crc;

    npu_uart_loader #(.CLK_HZ(10000), .FRAME_TIMEOUT_MS(100)) dut (
        .clk(clk), .rst(rst), .rx_byte(rx_byte), .rx_valid(rx_valid),
        .rx_error(rx_error), .bpm_byte_valid(bpm_byte_valid),
        .bpm_parser_clear(bpm_parser_clear), .cnn_id(cnn_id),
        .cnn_status(cnn_status), .cnn_class(cnn_class),
        .cnn_normal(cnn_normal), .cnn_afib(cnn_afib)
    );

    always @(posedge clk) if (!rst) begin
        if (bpm_byte_valid) bpm_count = bpm_count + 1;
        if (dut.npu_sample_we) begin
            write_count = write_count + 1;
            if (dut.npu_busy)
                $fatal(1, "NPU input write asserted while busy");
            if (dut.npu_sample_addr >= 640)
                $fatal(1, "NPU input address outside 0..639");
        end
        if (dut.npu_start) begin
            start_count = start_count + 1;
            if (dut.npu_busy || dut.npu_sample_we)
                $fatal(1, "Start overlapped busy or the final sample write");
        end
    end

    function automatic [15:0] crc16_byte;
        input [15:0] prior;
        input [7:0] data;
        integer bit_index;
        reg [15:0] next_crc;
        begin
            next_crc = prior ^ {data, 8'h00};
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
                next_crc = next_crc[15] ? (next_crc << 1) ^ 16'h1021
                                         : (next_crc << 1);
            crc16_byte = next_crc;
        end
    endfunction

    task automatic send_byte;
        input [7:0] data;
        begin
            @(negedge clk);
            rx_byte = data;
            rx_valid = 1;
            @(negedge clk);
            rx_valid = 0;
        end
    endtask

    task automatic covered_byte;
        input [7:0] data;
        begin
            crc = crc16_byte(crc, data);
            send_byte(data);
        end
    endtask

    task automatic send_header;
        input [15:0] request_id;
        input [15:0] count;
        begin
            send_byte(8'ha5);
            send_byte(8'h5a);
            crc = 16'hffff;
            covered_byte(request_id[15:8]);
            covered_byte(request_id[7:0]);
            covered_byte(count[15:8]);
            covered_byte(count[7:0]);
        end
    endtask

    // Marker embeds an otherwise valid BPM command in binary sample data.
    // The additional 80/7f/ff bytes cover signed INT8 endpoints and minus one.
    function automatic [7:0] marker_sample;
        input integer index;
        begin
            case (index)
                20: marker_sample = "B";
                21: marker_sample = "0";
                22: marker_sample = "7";
                23: marker_sample = "0";
                24: marker_sample = "V";
                25: marker_sample = 8'h0a;
                26: marker_sample = 8'h80;
                27: marker_sample = 8'h7f;
                28: marker_sample = 8'hff;
                default: marker_sample = index[7:0];
            endcase
        end
    endfunction

    task automatic send_frame;
        input [15:0] request_id;
        input integer vector_index;
        input [15:0] count;
        input integer corrupt_crc;
        integer index;
        reg [15:0] wire_crc;
        begin
            send_header(request_id, count);
            for (index = 0; index < 640; index = index + 1)
                covered_byte(vector_index < 0 ? marker_sample(index)
                    : samples[vector_index * 640 + index]);
            wire_crc = crc ^ (corrupt_crc ? 16'h0001 : 16'h0000);
            send_byte(wire_crc[15:8]);
            send_byte(wire_crc[7:0]);
            repeat (4) @(negedge clk);
        end
    endtask

    task automatic check_bpm_passthrough;
        integer previous_count;
        begin
            previous_count = bpm_count;
            send_byte("B"); send_byte("0"); send_byte("8");
            send_byte("5"); send_byte("V"); send_byte(8'h0a);
            repeat (2) @(negedge clk);
            if (bpm_count != previous_count + 6)
                $fatal(1, "BPM byte forwarding did not recover");
        end
    endtask

    initial begin
        $readmemh("data/samples.mem", samples);
        $readmemh("data/scores.mem", scores);
        repeat (4) @(negedge clk);
        rst = 0;
        repeat (2) @(negedge clk);
        if (cnn_status !== 0 || cnn_id !== 0)
            $fatal(1, "Loader metadata did not reset");
        check_bpm_passthrough;

        saved_bpm = bpm_count;
        send_frame(16'hbad0, -1, 16'd640, 1);
        if (start_count != 0 || !cnn_status[3] || cnn_status[2])
            $fatal(1, "Bad CRC started inference or failed to terminate with error");
        if (bpm_count != saved_bpm)
            $fatal(1, "Binary payload leaked into BPM parser");
        if (dut.npu_core.input_window[26] !== -8'sd128 ||
            dut.npu_core.input_window[27] !== 8'sd127 ||
            dut.npu_core.input_window[28] !== -8'sd1)
            $fatal(1, "Signed INT8 sample bits changed during transport");
        check_bpm_passthrough;

        saved_writes = write_count;
        saved_bpm = bpm_count;
        send_frame(16'hbad1, -1, 16'd639, 0);
        if (start_count != 0 || write_count != saved_writes ||
            bpm_count != saved_bpm || !cnn_status[3])
            $fatal(1, "Invalid length was not rejected and isolated");
        check_bpm_passthrough;

        send_header(16'hbad2, 16'd640);
        repeat (17) covered_byte(8'h80);
        repeat (1100) @(negedge clk);
        if (start_count != 0 || cnn_status[2] || !cnn_status[3])
            $fatal(1, "Truncated frame timeout did not abort without inference");
        check_bpm_passthrough;

        send_header(16'hbad3, 16'd640);
        covered_byte(8'hfe);
        @(negedge clk); rx_error = 1;
        @(negedge clk); rx_error = 0;
        repeat (1100) @(negedge clk);
        if (start_count != 0 || cnn_status[2] || !cnn_status[3])
            $fatal(1, "UART error frame did not abort without inference");
        check_bpm_passthrough;
        $display("PASS loader malformed length/CRC, payload isolation, signed INT8, timeout and framing-error recovery");

        for (frame = 0; frame < 10; frame = frame + 1) begin
            saved_starts = start_count;
            saved_writes = write_count;
            saved_bpm = bpm_count;
            send_frame(16'h1200 + frame, frame, 16'd640, 0);
            if (start_count != saved_starts + 1 ||
                write_count != saved_writes + 640 || !cnn_status[1] ||
                cnn_status[0] || cnn_status[3] || cnn_id !== (16'h1200 + frame))
                $fatal(1, "Valid vector %0d was not accepted once with 640 writes", frame);
            if (bpm_count != saved_bpm)
                $fatal(1, "Reference-vector bytes leaked into BPM parser");
            for (i = 0; i < 640; i = i + 1)
                if (dut.npu_core.input_window[i] !== samples[frame * 640 + i])
                    $fatal(1, "Vector %0d sample %0d was altered", frame, i);

            if (frame == 0) begin
                saved_writes = write_count;
                saved_bpm = bpm_count;
                send_frame(16'hdead, -1, 16'd640, 0);
                if (write_count != saved_writes || start_count != 1 ||
                    bpm_count != saved_bpm || cnn_id !== 16'h1200)
                    $fatal(1, "Busy frame overwrote active samples, ID or BPM");
                check_bpm_passthrough;
                $display("PASS busy frame rejected without sample writes; BPM remains available");
            end

            // Start another envelope shortly before inference finishes.
            // Busy at its first byte must reject the WHOLE envelope even
            // though most of its payload arrives after busy falls.
            if (frame == 9) begin
                cycles = 0;
                while (dut.npu_core.layer != 2'd2 && cycles < 1000000) begin
                    @(negedge clk);
                    cycles = cycles + 1;
                end
                if (!dut.npu_busy || dut.npu_core.layer != 2'd2)
                    $fatal(1, "Could not reach final layer for busy boundary test");
                saved_writes = write_count;
                saved_bpm = bpm_count;
                send_frame(16'hbeef, -1, 16'd640, 0);
                if (write_count != saved_writes || start_count != 10 ||
                    bpm_count != saved_bpm || cnn_id !== 16'h1209 ||
                    !cnn_status[0] || cnn_status[1])
                    $fatal(1, "Busy-to-idle boundary admitted part of a rejected frame");
                $display("PASS busy rejection remains locked when computation finishes mid-payload");
            end

            cycles = 0;
            while (!cnn_status[0] && cycles < 1000000) begin
                @(negedge clk);
                cycles = cycles + 1;
            end
            if (!cnn_status[0] || cnn_status[1] || cnn_id !== (16'h1200 + frame))
                $fatal(1, "Vector %0d completion/ID was not latched", frame);
            if (cnn_normal !== scores[2 * frame] ||
                cnn_afib !== scores[2 * frame + 1] ||
                cnn_class !== (scores[2 * frame + 1] > scores[2 * frame]))
                $fatal(1, "Vector %0d got scores %0d,%0d class %0d; expected %0d,%0d",
                    frame, cnn_normal, cnn_afib, cnn_class,
                    scores[2 * frame], scores[2 * frame + 1]);
            repeat (20) @(negedge clk);
            if (!cnn_status[0] || cnn_normal !== scores[2 * frame] ||
                cnn_afib !== scores[2 * frame + 1] || dut.npu_done)
                $fatal(1, "One-cycle NPU done was not retained as a stable result");
            check_bpm_passthrough;
            $display("PASS transport vector %0d: ID=%04x normal=%0d afib=%0d class=%0d",
                frame, cnn_id, cnn_normal, cnn_afib, cnn_class);
        end
        if (start_count != 10)
            $fatal(1, "Expected exactly ten accepted inference starts");
        $display("PASS tb_npu_transport: all ten reference vectors and transport guards");
        $finish;
    end

    initial begin
        #100000000;
        $fatal(1, "Global transport simulation watchdog expired");
    end
endmodule
