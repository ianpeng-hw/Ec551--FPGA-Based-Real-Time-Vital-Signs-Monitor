`timescale 1ns/1ps

// Exercise the actual asynchronous 8N1 receiver and unchanged BPM display.
// Scaled 16 clocks/bit keeps simulation short while preserving UART timing.
module tb_npu_uart_wire;
    localparam integer BIT_CYCLES = 16;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1, uart_rx = 1;
    wire [6:0] seg;
    wire [7:0] an;
    wire dp;
    wire [15:0] cnn_id;
    wire [3:0] cnn_status;
    wire cnn_class;
    wire signed [20:0] cnn_normal, cnn_afib;
    reg signed [7:0] samples [0:6399];
    reg signed [20:0] scores [0:19];
    reg [15:0] crc;
    integer starts = 0, writes = 0, i, cycles, previous_writes;

    bpm_uart_display #(.CLK_HZ(160000), .BAUD(10000),
        .TIMEOUT_MS(200000), .DIGIT_SCAN_HZ(1000)) dut (
        .clk(clk), .reset(reset), .uart_rx(uart_rx), .seg(seg), .an(an), .dp(dp),
        .cnn_id(cnn_id), .cnn_status(cnn_status), .cnn_class(cnn_class),
        .cnn_normal(cnn_normal), .cnn_afib(cnn_afib)
    );

    always @(posedge clk) if (!dut.rst) begin
        if (dut.npu_loader.npu_start) starts = starts + 1;
        if (dut.npu_loader.npu_sample_we) begin
            writes = writes + 1;
            if (dut.npu_loader.npu_busy)
                $fatal(1, "Wire test observed input write during NPU busy");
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

    task automatic serial_byte;
        input [7:0] data;
        integer bit_index;
        begin
            @(negedge clk); uart_rx = 0;
            repeat (BIT_CYCLES) @(negedge clk);
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                uart_rx = data[bit_index];
                repeat (BIT_CYCLES) @(negedge clk);
            end
            uart_rx = 1;
            repeat (BIT_CYCLES) @(negedge clk);
        end
    endtask

    task automatic covered_byte;
        input [7:0] data;
        begin
            crc = crc16_byte(crc, data);
            serial_byte(data);
        end
    endtask

    task automatic send_header;
        input [15:0] request_id;
        begin
            serial_byte(8'ha5); serial_byte(8'h5a);
            crc = 16'hffff;
            covered_byte(request_id[15:8]); covered_byte(request_id[7:0]);
            covered_byte(8'h02); covered_byte(8'h80);
        end
    endtask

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
                default: marker_sample = index[7:0];
            endcase
        end
    endfunction

    task automatic send_frame;
        input [15:0] request_id;
        input integer reference_payload;
        input integer bad_crc;
        integer index;
        reg [15:0] wire_crc;
        begin
            send_header(request_id);
            for (index = 0; index < 640; index = index + 1)
                covered_byte(reference_payload ? samples[index] : marker_sample(index));
            wire_crc = crc ^ (bad_crc ? 16'h0100 : 16'h0000);
            serial_byte(wire_crc[15:8]); serial_byte(wire_crc[7:0]);
            repeat (8) @(negedge clk);
        end
    endtask

    task automatic bpm_command;
        input [7:0] hundreds, tens, ones, status;
        begin
            serial_byte("B"); serial_byte(hundreds); serial_byte(tens);
            serial_byte(ones); serial_byte(status); serial_byte(8'h0a);
            repeat (8) @(negedge clk);
        end
    endtask

    initial begin
        $readmemh("data/samples.mem", samples);
        $readmemh("data/scores.mem", scores);
        repeat (6) @(negedge clk);
        reset = 0;
        repeat (6) @(negedge clk);
        bpm_command("0", "8", "5", "V");
        if (!dut.display_valid || dut.display_bpm != 85 || dut.display_held)
            $fatal(1, "Initial BPM command failed at UART pins");

        send_frame(16'hbad0, 0, 1);
        if (starts || !cnn_status[3] || !dut.display_valid || dut.display_bpm != 85)
            $fatal(1, "Bad-CRC payload influenced inference or displayed BPM");

        send_header(16'hbad1);
        covered_byte(8'h80);
        repeat (16100) @(negedge clk);
        if (starts || cnn_status[2] || !cnn_status[3])
            $fatal(1, "Wire-level truncated frame did not timeout");
        bpm_command("0", "9", "1", "H");
        if (!dut.display_valid || dut.display_bpm != 91 || !dut.display_held)
            $fatal(1, "BPM did not recover after wire timeout");

        // A low stop bit must abort an active frame and require no inference.
        send_header(16'hbad2);
        @(negedge clk); uart_rx = 0;
        repeat (11 * BIT_CYCLES) @(negedge clk);
        uart_rx = 1;
        repeat (16100) @(negedge clk);
        if (starts || cnn_status[2] || !cnn_status[3])
            $fatal(1, "Wire framing error did not abort the NPU frame");
        bpm_command("0", "9", "2", "V");
        if (!dut.display_valid || dut.display_bpm != 92 || dut.display_held)
            $fatal(1, "BPM did not recover after wire framing error");

        send_frame(16'hcafe, 1, 0);
        if (starts != 1 || !cnn_status[1] || cnn_status[0] || cnn_status[3] ||
            cnn_id !== 16'hcafe || dut.display_bpm != 92)
            $fatal(1, "Valid reference frame did not start exactly one inference");
        previous_writes = writes;
        send_frame(16'hdead, 0, 0);
        if (starts != 1 || writes != previous_writes || cnn_id !== 16'hcafe ||
            dut.display_bpm != 92)
            $fatal(1, "Busy frame was not isolated from samples, ID and BPM");
        bpm_command("1", "0", "1", "V");
        if (!dut.display_valid || dut.display_bpm != 101 || !cnn_status[1])
            $fatal(1, "BPM command was blocked during NPU inference");

        cycles = 0;
        while (!cnn_status[0] && cycles < 1000000) begin
            @(negedge clk);
            cycles = cycles + 1;
        end
        if (!cnn_status[0] || cnn_status[1] || cnn_id !== 16'hcafe ||
            cnn_normal !== scores[0] || cnn_afib !== scores[1] ||
            cnn_class !== (scores[1] > scores[0]))
            $fatal(1, "UART reference scores or completed request ID do not match");
        bpm_command("0", "0", "0", "I");
        if (dut.display_valid || dut.display_held)
            $fatal(1, "Invalid BPM command failed after NPU completion");
        if (!cnn_status[0] || cnn_normal !== scores[0] || cnn_afib !== scores[1])
            $fatal(1, "BPM traffic changed the retained NPU result");
        $display("PASS tb_npu_uart_wire: actual 8N1 RX, BPM V/H/I before/during/after, binary payload isolation, CRC, timeout, framing error, busy guard, exact reference scores");
        $finish;
    end

    initial begin
        #15000000;
        $fatal(1, "Global UART simulation watchdog expired");
    end
endmodule
