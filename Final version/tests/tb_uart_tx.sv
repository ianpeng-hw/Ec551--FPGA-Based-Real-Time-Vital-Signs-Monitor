`timescale 1ns / 1ps

// Decode the wire, including start/stop timing; no transmitter state is read.
// The scaled clock keeps the production baud rate and 100 Hz sample cadence.
module tb_uart_tx;
    localparam integer CLK_HZ = 1152000;
    localparam integer BAUD = 115200;
    localparam integer BIT_CYCLES = CLK_HZ / BAUD;
    localparam integer SAMPLE_CYCLES = CLK_HZ / 100;
    localparam integer PERIODIC_FRAMES = 20;

    reg clk = 0;
    always #(500000000.0 / CLK_HZ) clk = ~clk;

    reg rst = 1;
    reg sample_valid = 0;
    reg [17:0] red = 0, ir = 0;
    reg signed [23:0] filtered_ir = 0;
    reg [7:0] bpm = 0;
    reg bpm_valid = 0;
    reg [15:0] cnn_id = 0;
    reg [3:0] cnn_status = 0;
    reg cnn_class = 0;
    reg [20:0] cnn_normal = 0, cnn_afib = 0;
    wire tx, overrun;

    ppg_monitor_uart #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut (
        .clk(clk), .rst(rst), .sample_valid(sample_valid),
        .red(red), .ir(ir), .filtered_ir(filtered_ir),
        .bpm(bpm), .bpm_valid(bpm_valid),
        .cnn_id(cnn_id), .cnn_status(cnn_status), .cnn_class(cnn_class),
        .cnn_normal(cnn_normal), .cnn_afib(cnn_afib),
        .tx(tx), .overrun(overrun)
    );

    string expected_frames [0:PERIODIC_FRAMES+3];
    integer expected_count = 0;
    integer received_count = 0;
    integer decoded_bytes = 0;
    string received_frame = "";
    reg [7:0] received_byte;
    integer bit_number;
    integer i;

    function automatic string uppercase(input string value);
        integer k;
        begin
            for (k = 0; k < value.len(); k = k + 1)
                if (value[k] >= "a" && value[k] <= "f")
                    value[k] = value[k] - 8'd32;
            uppercase = value;
        end
    endfunction

    task automatic queue_current_frame(input reg [15:0] sequence_value);
        string expected_frame;
        begin
            expected_frame = uppercase($sformatf(
                "M,%04h,%05h,%05h,%06h,%02h,%01h,N,%04h,%01h,%01h,%06h,%06h\n",
                sequence_value, red, ir, filtered_ir, bpm, bpm_valid,
                cnn_id, cnn_status, cnn_class,
                {3'b000, cnn_normal}, {3'b000, cnn_afib}));
            if (expected_frame.len() != 56)
                $fatal(1, "Test expected packet has incorrect length");
            expected_frames[expected_count] = expected_frame;
            expected_count = expected_count + 1;
        end
    endtask

    task automatic pulse_sample;
        begin
            @(negedge clk);
            sample_valid = 1;
            @(negedge clk);
            sample_valid = 0;
        end
    endtask

    // Change every field while a packet is being serialized. The decoded
    // packet must retain the values present on its acceptance edge.
    task automatic poison_inputs;
        begin
            red = 18'h15555;
            ir = 18'h2aaaa;
            filtered_ir = 24'h654321;
            bpm = 8'h12;
            bpm_valid = 0;
            cnn_id = 16'hdead;
            cnn_status = 4'h8;
            cnn_class = 0;
            cnn_normal = 21'h0abcde;
            cnn_afib = 21'h123456;
        end
    endtask

    task automatic wait_for_frames(input integer target);
        begin
            wait (received_count == target);
            // Finish the final stop bit before supplying another sample.
            repeat (2 * BIT_CYCLES) @(negedge clk);
        end
    endtask

    // Independent 8N1 receiver: find a start edge, sample at bit centers,
    // assemble LSB first, and check both framing bits on the actual tx pin.
    initial begin
        forever begin
            @(negedge tx);
            repeat (BIT_CYCLES / 2) @(negedge clk);
            if (tx !== 1'b0)
                $fatal(1, "UART start bit is not low");
            for (bit_number = 0; bit_number < 8; bit_number = bit_number + 1) begin
                repeat (BIT_CYCLES) @(negedge clk);
                if (tx !== 1'b0 && tx !== 1'b1)
                    $fatal(1, "Unknown UART data bit");
                received_byte[bit_number] = tx;
            end
            repeat (BIT_CYCLES) @(negedge clk);
            if (tx !== 1'b1)
                $fatal(1, "UART stop bit is not high");
            decoded_bytes = decoded_bytes + 1;
            received_frame = {received_frame, received_byte};
            if (received_frame.len() > 56)
                $fatal(1, "Packet exceeded 56 bytes without LF");
            if (received_byte == 8'h0a) begin
                if (received_count >= expected_count)
                    $fatal(1, "Unexpected extra UART frame: %s", received_frame);
                if (received_frame.len() != 56)
                    $fatal(1, "Frame %0d has %0d bytes", received_count, received_frame.len());
                if (received_frame != expected_frames[received_count])
                    $fatal(1, "Frame %0d mismatch\nexpected: %sreceived: %s",
                        received_count, expected_frames[received_count], received_frame);
                received_count = received_count + 1;
                received_frame = "";
            end
        end
    end

    initial begin
        // Long enough for all 20 samples, but bounds stalls and missing LF.
        repeat (SAMPLE_CYCLES * (PERIODIC_FRAMES + 5)) @(posedge clk);
        $fatal(1, "UART test timed out: received %0d of %0d frames", received_count, expected_count);
    end

    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        if (tx !== 1'b1 || overrun !== 1'b0)
            $fatal(1, "Reset did not produce idle UART and clear overrun");

        // Boundary values exercise zero padding, negative two's complement
        // fields, all status bits, class one, and uppercase hexadecimal.
        red = 18'h3ffff;
        ir = 0;
        filtered_ir = 24'h800001;
        bpm = 8'hff;
        bpm_valid = 1;
        cnn_id = 16'hcafe;
        cnn_status = 4'hf;
        cnn_class = 1;
        cnn_normal = 21'h1fffff;
        cnn_afib = 21'h100000;
        queue_current_frame(16'h0000);
        pulse_sample();
        repeat (17) @(negedge clk);
        poison_inputs();

        // A rejected sample must set sticky overrun, consume a sequence
        // number, and never alter the packet already on the wire.
        pulse_sample();
        if (overrun !== 1'b1)
            $fatal(1, "Busy sample did not assert overrun");
        wait_for_frames(1);

        red = 18'h00001;
        ir = 18'h3abcd;
        filtered_ir = 24'h7fffff;
        bpm = 8'h01;
        bpm_valid = 0;
        cnn_id = 16'h0123;
        cnn_status = 4'h2;
        cnn_class = 0;
        cnn_normal = 21'h0fffff;
        cnn_afib = 21'h000001;
        queue_current_frame(16'h0002);
        pulse_sample();
        poison_inputs();
        wait_for_frames(2);
        if (overrun !== 1'b1)
            $fatal(1, "Overrun did not remain set until reset");

        @(negedge clk);
        rst = 1;
        repeat (4) @(negedge clk);
        rst = 0;
        if (overrun !== 1'b0 || tx !== 1'b1)
            $fatal(1, "Reset did not clear overrun and return tx to idle");

        // Each sample is exactly CLK_HZ/100 clocks after the previous one.
        // The fixed 56-byte packet must finish before the next 100 Hz sample.
        for (i = 0; i < PERIODIC_FRAMES; i = i + 1) begin
            red = 18'h12345 + i;
            ir = 18'h23456 - i;
            filtered_ir = -i;
            bpm = 60 + i;
            bpm_valid = i[0];
            cnn_id = 16'hfed0 + i;
            cnn_status = i[3:0];
            cnn_class = i[0];
            cnn_normal = 21'h100000 + i;
            cnn_afib = 21'h0fffff - i;
            queue_current_frame(i[15:0]);
            pulse_sample();
            poison_inputs();
            repeat (SAMPLE_CYCLES - 2) @(negedge clk);
            if (overrun !== 1'b0)
                $fatal(1, "100 Hz sample %0d caused UART overrun", i);
            if (received_count != i + 3)
                $fatal(1, "100 Hz frame %0d did not complete before next sample", i);
        end

        if (decoded_bytes != 56 * (PERIODIC_FRAMES + 2))
            $fatal(1, "Incorrect total byte count: %0d", decoded_bytes);
        if (received_frame.len() != 0 || tx !== 1'b1)
            $fatal(1, "UART did not remain idle after the final frame");
        $display("PASS: %0d decoded 56-byte 8N1 frames, atomic fields, sequence gap, sticky overrun/reset, and 100 Hz throughput",
            received_count);
        $finish;
    end
endmodule
