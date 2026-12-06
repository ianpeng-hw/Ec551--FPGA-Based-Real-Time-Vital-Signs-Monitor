`timescale 1ns / 1ps

// =============================================
// EC551 - MAX30102 + Butterworth + UART
//
// Live signal processing:
//
// MAX30102
//    |
//    | raw RED + IR
//    v
// Butterworth Filter (IR)
//    |
//    | filtered IR
//    v
// UART Transmitter
//    |
//    v
// Python Dashboard
//
// BPM is currently calculated by Python.
// =============================================

module max30102_filtered_top #(
    parameter integer CLK_HZ = 100000000,
    parameter integer I2C_TICK_CYCLES = 250,
    parameter NPU_WEIGHTS_FILE = "data/weights.mem",
    parameter NPU_BIASES_FILE = "data/biases.mem"
)(
    input wire clk,
    input wire reset,

    inout wire scl,
    inout wire sda,

    output wire [15:0] led,
    output wire uart_tx,

    input wire uart_rx,
    output wire [6:0] seg,
    output wire [7:0] an,
    output wire dp
);

    // =========================================
    // 1. RESET SYNCHRONIZATION
    // =========================================

    (* ASYNC_REG = "TRUE" *)
    reg [1:0] reset_sync = 2'b00;

    always @(posedge clk) begin
        reset_sync <= {
            reset_sync[0],
            reset
        };
    end

    wire rst = reset_sync[1];

    // =========================================
    // 2. RAW SENSOR SIGNALS
    // =========================================

    wire [15:0] sensor_led;

    wire [17:0] red;
    wire [17:0] ir;

    wire sample_valid;

    // =========================================
    // 3. EXISTING MAX30102 SENSOR INTERFACE
    // =========================================

    max30102_stream_sensor #(
        .CLK_HZ(CLK_HZ),
        .I2C_TICK_CYCLES(I2C_TICK_CYCLES)
    ) sensor (
        .clk(clk),
        .reset(reset),

        .scl(scl),
        .sda(sda),

        .led(sensor_led),

        .sample_valid(sample_valid),

        .red_out(red),
        .ir_out(ir)
    );

    // =========================================
    // 4. SAVE RAW RED AND IR VALUES
    // =========================================

    // The Butterworth filter needs several
    // clock cycles to finish processing.
    //
    // Store the corresponding raw measurements
    // until filtered_valid becomes HIGH.

    reg [17:0] red_latched = 18'd0;
    reg [17:0] ir_latched = 18'd0;

    always @(posedge clk) begin

        if (rst) begin

            red_latched <= 0;
            ir_latched <= 0;

        end else if (sample_valid) begin

            red_latched <= red;
            ir_latched <= ir;

        end
    end

    // =========================================
    // 5. BUTTERWORTH FILTER SIGNALS
    // =========================================

    wire signed [23:0] filtered_ir;

    wire filtered_valid;
    wire filter_busy;
    wire filter_overrun;

    // =========================================
    // 6. EXISTING VERILOG BUTTERWORTH FILTER
    // =========================================

    ppg_butterworth_bp ir_filter (
        .clk(clk),
        .rst(rst),

        .sample_valid(sample_valid),
        .raw_ppg(ir),

        .filtered_sample(filtered_ir),
        .filtered_valid(filtered_valid),

        .busy(filter_busy),
        .overrun(filter_overrun)
    );

    // =========================================
    // 7. BPM PLACEHOLDER
    // =========================================

    // Our Python dashboard currently
    // calculates BPM using autocorrelation.
    //
    // Once we build a verified Verilog
    // BPM module, these two signals can
    // be connected to that module instead.

    wire [7:0] bpm = 8'd0;
    wire bpm_valid = 1'b0;

    // =========================================
    // 8. NEW UART TRANSMITTER
    // =========================================

    wire uart_overrun;
    wire [15:0] cnn_id;
    wire [3:0] cnn_status;
    wire cnn_class;
    wire [20:0] cnn_normal;
    wire [20:0] cnn_afib;

    ppg_monitor_uart #(
        .CLK_HZ(CLK_HZ),
        .BAUD(115200)
    ) sender (
        .clk(clk),
        .rst(rst),

        // IMPORTANT:
        // Transmit only AFTER filtering
        // is complete.
        .sample_valid(filtered_valid),

        // Raw measurements saved earlier
        .red(red_latched),
        .ir(ir_latched),

        // Actual Verilog-filtered output
        .filtered_ir(filtered_ir),

        // Python currently calculates BPM
        .bpm(bpm),
        .bpm_valid(bpm_valid),

        .cnn_id(cnn_id),
        .cnn_status(cnn_status),
        .cnn_class(cnn_class),
        .cnn_normal(cnn_normal),
        .cnn_afib(cnn_afib),

        .tx(uart_tx),
        .overrun(uart_overrun)
    );

    // =========================================
    // 9. FILTER OUTPUT LED INDICATORS
    // =========================================

    reg [6:0] filtered_count = 7'd0;
    reg filtered_sign = 1'b0;

    always @(posedge clk) begin

        if (rst) begin

            filtered_count <= 0;
            filtered_sign <= 0;

        end else if (filtered_valid) begin

            filtered_count <=
                filtered_count + 1'b1;

            filtered_sign <=
                filtered_ir[23];

        end
    end

    // =========================================
    // 10. FPGA LED OUTPUTS
    // =========================================

    // LED15 = sensor ready, no overrun
    // LED14 = sensor error or overrun
    // LED13 = filtered signal sign
    // LED12 = filtered sample activity
    // LED0-11 = raw sensor intensity bars

    assign led = {
        sensor_led[15] &&
            !filter_overrun &&
            !uart_overrun,

        sensor_led[14] ||
            filter_overrun ||
            uart_overrun,

        filtered_sign,

        filtered_count[6],

        sensor_led[11:0]
    };

    // Display the BPM sent back by Python.
    bpm_uart_display #(
        .CLK_HZ(CLK_HZ),
        .BAUD(115200),
        .NPU_WEIGHTS_FILE(NPU_WEIGHTS_FILE),
        .NPU_BIASES_FILE(NPU_BIASES_FILE)
    ) bpm_display (
        .clk(clk),
        .reset(reset),
        .uart_rx(uart_rx),
        .cnn_id(cnn_id),
        .cnn_status(cnn_status),
        .cnn_class(cnn_class),
        .cnn_normal(cnn_normal),
        .cnn_afib(cnn_afib),
        .seg(seg),
        .an(an),
        .dp(dp)
    );

endmodule


// Binary request loader on the shared, decoded UART byte stream.
//
// A5 5A | request_id BE16 | 02 80 | signed samples[640] | CRC BE16
// CRC16-CCITT-FALSE covers the ID, count, and payload. Rejected requests
// consume the same fixed-size envelope, keeping arbitrary binary samples
// away from the ASCII BPM parser. A 100 ms byte gap abandons the envelope.
//
// The public ID always names the accepted compute/result, never a rejected
// request. The protocol-error bit is sticky until reset or a CRC-valid new
// request. A busy rejection can therefore coexist with the previous result.
module npu_uart_loader #(
    parameter integer CLK_HZ = 100000000,
    parameter integer FRAME_TIMEOUT_MS = 100,
    parameter NPU_WEIGHTS_FILE = "data/weights.mem",
    parameter NPU_BIASES_FILE = "data/biases.mem"
)(
    input wire clk,
    input wire rst,
    input wire [7:0] rx_byte,
    input wire rx_valid,
    input wire rx_error,
    output wire bpm_byte_valid,
    output wire bpm_parser_clear,
    output reg [15:0] cnn_id = 0,
    output wire [3:0] cnn_status,
    output reg cnn_class = 0,
    output reg [20:0] cnn_normal = 0,
    output reg [20:0] cnn_afib = 0
);
    localparam integer FRAME_TIMEOUT_CYCLES =
        ((CLK_HZ / 1000) * FRAME_TIMEOUT_MS > 0)
        ? (CLK_HZ / 1000) * FRAME_TIMEOUT_MS : 1;
    localparam [3:0] FRAME_IDLE = 4'd0,
                     FRAME_MAGIC = 4'd1,
                     FRAME_ID_HI = 4'd2,
                     FRAME_ID_LO = 4'd3,
                     FRAME_LEN_HI = 4'd4,
                     FRAME_LEN_LO = 4'd5,
                     FRAME_PAYLOAD = 4'd6,
                     FRAME_CRC_HI = 4'd7,
                     FRAME_CRC_LO = 4'd8;

    reg [3:0] frame_state = FRAME_IDLE;
    reg [31:0] frame_age = 0;
    reg [15:0] frame_id = 0;
    reg [7:0] frame_length_hi = 0;
    reg [9:0] payload_index = 0;
    reg [15:0] frame_crc = 16'hFFFF;
    reg [7:0] received_crc_hi = 0;
    reg reject_frame = 0;
    reg protocol_error = 0;
    reg result_valid = 0;

    reg npu_start = 0;
    wire npu_busy;
    wire npu_done;
    wire npu_predicted_class;
    wire signed [20:0] npu_normal_score;
    wire signed [20:0] npu_afib_score;
    wire compute_busy = npu_busy || npu_start;
    wire frame_loading = frame_state >= FRAME_ID_HI;
    wire frame_timed_out = frame_state != FRAME_IDLE &&
                          !rx_valid && !rx_error &&
                          frame_age >= FRAME_TIMEOUT_CYCLES - 1;

    // In MAGIC, an unrelated ASCII B can immediately start a BPM command.
    // A5 and 5A are always swallowed as part of a candidate binary prefix.
    assign bpm_byte_valid = rx_valid && !rx_error &&
        ((frame_state == FRAME_IDLE && rx_byte != 8'hA5) ||
         (frame_state == FRAME_MAGIC &&
          rx_byte != 8'hA5 && rx_byte != 8'h5A));
    assign bpm_parser_clear = rx_error || frame_timed_out ||
                             (rx_valid && !bpm_byte_valid);

    assign cnn_status = {protocol_error, frame_loading,
                         compute_busy, result_valid};

    // Write only while idle and only within the exact 640-sample payload.
    // Both CRC bytes are received after the final write before start pulses.
    wire npu_sample_we = frame_state == FRAME_PAYLOAD &&
                         rx_valid && !rx_error && !reject_frame &&
                         !compute_busy;
    wire [9:0] npu_sample_addr = payload_index;
    wire signed [7:0] npu_sample_in = rx_byte;

    npu #(
        .WEIGHTS_FILE(NPU_WEIGHTS_FILE),
        .BIASES_FILE(NPU_BIASES_FILE)
    ) npu_core (
        .clk(clk), .rst(rst),
        .sample_we(npu_sample_we),
        .sample_addr(npu_sample_addr), .sample_in(npu_sample_in),
        .start(npu_start), .busy(npu_busy), .done(npu_done),
        .predicted_class(npu_predicted_class),
        .normal_score(npu_normal_score), .afib_score(npu_afib_score)
    );

    function [15:0] crc16_byte;
        input [15:0] crc;
        input [7:0] value;
        reg [15:0] next_crc;
        integer bit_index;
        begin
            next_crc = crc ^ {value, 8'h00};
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
                next_crc = next_crc[15]
                    ? (next_crc << 1) ^ 16'h1021 : next_crc << 1;
            crc16_byte = next_crc;
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            frame_state <= FRAME_IDLE;
            frame_age <= 0;
            frame_id <= 0;
            frame_length_hi <= 0;
            payload_index <= 0;
            frame_crc <= 16'hFFFF;
            received_crc_hi <= 0;
            reject_frame <= 0;
            protocol_error <= 0;
            result_valid <= 0;
            cnn_id <= 0;
            cnn_class <= 0;
            cnn_normal <= 0;
            cnn_afib <= 0;
            npu_start <= 0;
        end else begin
            npu_start <= 0;

            // done is one cycle wide; telemetry must retain the result.
            if (npu_done) begin
                cnn_class <= npu_predicted_class;
                cnn_normal <= npu_normal_score;
                cnn_afib <= npu_afib_score;
                result_valid <= 1;
            end

            if (frame_state == FRAME_IDLE || rx_valid || rx_error)
                frame_age <= 0;
            else if (!frame_timed_out)
                frame_age <= frame_age + 1'b1;

            // Lock a busy rejection for the rest of this envelope, even
            // if the preceding inference finishes during reception.
            if (frame_loading && compute_busy) begin
                reject_frame <= 1;
                protocol_error <= 1;
            end

            if (frame_timed_out) begin
                frame_state <= FRAME_IDLE;
                frame_age <= 0;
                reject_frame <= 1;
                protocol_error <= 1;
            end else if (rx_valid || rx_error) begin
                // A bad stop bit aborts acceptance immediately. It still
                // consumes its known position in an established envelope,
                // so later payload bytes cannot masquerade as BPM packets.
                if (rx_error) begin
                    reject_frame <= 1;
                    protocol_error <= 1;
                end

                case (frame_state)
                    FRAME_IDLE: begin
                        if (rx_valid && !rx_error && rx_byte == 8'hA5) begin
                            frame_state <= FRAME_MAGIC;
                            reject_frame <= compute_busy;
                        end
                    end
                    FRAME_MAGIC: begin
                        if (rx_error) begin
                            frame_state <= FRAME_IDLE;
                        end else if (rx_byte == 8'h5A) begin
                            frame_state <= FRAME_ID_HI;
                            frame_crc <= 16'hFFFF;
                            payload_index <= 0;
                            reject_frame <= reject_frame || compute_busy;
                            if (reject_frame || compute_busy)
                                protocol_error <= 1;
                        end else if (rx_byte == 8'hA5) begin
                            // Allow overlapping A5 A5 5A synchronization.
                            reject_frame <= compute_busy;
                        end else begin
                            frame_state <= FRAME_IDLE;
                        end
                    end
                    FRAME_ID_HI: begin
                        frame_id[15:8] <= rx_byte;
                        frame_crc <= crc16_byte(frame_crc, rx_byte);
                        frame_state <= FRAME_ID_LO;
                    end
                    FRAME_ID_LO: begin
                        frame_id[7:0] <= rx_byte;
                        frame_crc <= crc16_byte(frame_crc, rx_byte);
                        frame_state <= FRAME_LEN_HI;
                    end
                    FRAME_LEN_HI: begin
                        frame_length_hi <= rx_byte;
                        frame_crc <= crc16_byte(frame_crc, rx_byte);
                        frame_state <= FRAME_LEN_LO;
                    end
                    FRAME_LEN_LO: begin
                        frame_crc <= crc16_byte(frame_crc, rx_byte);
                        if ({frame_length_hi, rx_byte} != 16'd640) begin
                            reject_frame <= 1;
                            protocol_error <= 1;
                        end
                        frame_state <= FRAME_PAYLOAD;
                    end
                    FRAME_PAYLOAD: begin
                        frame_crc <= crc16_byte(frame_crc, rx_byte);
                        if (payload_index == 10'd639)
                            frame_state <= FRAME_CRC_HI;
                        else
                            payload_index <= payload_index + 1'b1;
                    end
                    FRAME_CRC_HI: begin
                        received_crc_hi <= rx_byte;
                        frame_state <= FRAME_CRC_LO;
                    end
                    FRAME_CRC_LO: begin
                        frame_state <= FRAME_IDLE;
                        if (!reject_frame && !rx_error && !compute_busy &&
                            {received_crc_hi, rx_byte} == frame_crc) begin
                            cnn_id <= frame_id;
                            result_valid <= 0;
                            protocol_error <= 0;
                            npu_start <= 1;
                        end else begin
                            protocol_error <= 1;
                        end
                    end
                    default: begin
                        frame_state <= FRAME_IDLE;
                        reject_frame <= 1;
                        protocol_error <= 1;
                    end
                endcase
            end
        end
    end
endmodule


// Host-to-FPGA packets:
// B070V\n : valid 70 BPM
// B070H\n : held previous estimate
// B000I\n : invalid, display ---
//
// seg[6:0] = {g,f,e,d,c,b,a}
// Segments, decimal point and digit enables are active-low.

module bpm_uart_display #(
    parameter integer CLK_HZ = 100000000,
    parameter integer BAUD = 115200,
    parameter integer TIMEOUT_MS = 2000,
    parameter integer DIGIT_SCAN_HZ = 1000,
    parameter NPU_WEIGHTS_FILE = "data/weights.mem",
    parameter NPU_BIASES_FILE = "data/biases.mem"
)(
    input wire clk,
    input wire reset,
    input wire uart_rx,

    output wire [15:0] cnn_id,
    output wire [3:0] cnn_status,
    output wire cnn_class,
    output wire [20:0] cnn_normal,
    output wire [20:0] cnn_afib,

    output reg [6:0] seg = 7'b1111111,
    output reg [7:0] an = 8'hFF,
    output reg dp = 1'b1
);

    localparam integer BIT_CYCLES =
        (CLK_HZ + BAUD/2) / BAUD;
    localparam integer HALF_BIT_CYCLES =
        BIT_CYCLES / 2;
    localparam integer TIMEOUT_CYCLES =
        (CLK_HZ/1000) * TIMEOUT_MS;
    localparam integer SCAN_CYCLES =
        CLK_HZ / DIGIT_SCAN_HZ;
    localparam integer BLINK_HALF_CYCLES =
        CLK_HZ / 2;

    // Synchronize reset and UART input.
    (* ASYNC_REG = "TRUE" *)
    reg [1:0] reset_sync = 2'b00;

    (* ASYNC_REG = "TRUE" *)
    reg [1:0] rx_sync = 2'b11;

    wire rst = reset_sync[1];

    always @(posedge clk) begin
        reset_sync <= {reset_sync[0], reset};
        rx_sync <= {rx_sync[0], uart_rx};
    end

    // UART receiver: 115200 baud, 8 data bits, no parity, 1 stop bit.
    localparam RX_IDLE    = 3'd0,
               RX_START   = 3'd1,
               RX_DATA    = 3'd2,
               RX_STOP    = 3'd3,
               RX_RECOVER = 3'd4;

    reg [2:0] rx_state = RX_IDLE;
    reg [31:0] rx_count = 0;
    reg [2:0] rx_bit = 0;
    reg [7:0] rx_shift = 0;
    reg [7:0] rx_byte = 0;
    reg rx_valid = 0;
    reg rx_error = 0;

    always @(posedge clk) begin
        rx_valid <= 1'b0;
        rx_error <= 1'b0;

        if (rst) begin
            rx_state <= RX_IDLE;
            rx_count <= 0;
            rx_bit <= 0;
            rx_shift <= 0;
            rx_byte <= 0;
        end else begin
            case (rx_state)
                RX_IDLE: if (!rx_sync[1]) begin
                    rx_count <= HALF_BIT_CYCLES - 1;
                    rx_state <= RX_START;
                end

                RX_START: begin
                    if (rx_count != 0)
                        rx_count <= rx_count - 1'b1;
                    else if (rx_sync[1])
                        rx_state <= RX_IDLE;
                    else begin
                        rx_count <= BIT_CYCLES - 1;
                        rx_bit <= 0;
                        rx_state <= RX_DATA;
                    end
                end

                RX_DATA: begin
                    if (rx_count != 0)
                        rx_count <= rx_count - 1'b1;
                    else begin
                        rx_shift[rx_bit] <= rx_sync[1];
                        rx_count <= BIT_CYCLES - 1;

                        if (rx_bit == 3'd7)
                            rx_state <= RX_STOP;
                        else
                            rx_bit <= rx_bit + 1'b1;
                    end
                end

                RX_STOP: begin
                    if (rx_count != 0)
                        rx_count <= rx_count - 1'b1;
                    else if (rx_sync[1]) begin
                        rx_byte <= rx_shift;
                        rx_valid <= 1'b1;
                        rx_state <= RX_IDLE;
                    end else begin
                        rx_error <= 1'b1;
                        rx_state <= RX_RECOVER;
                    end
                end

                RX_RECOVER: if (rx_sync[1])
                    rx_state <= RX_IDLE;

                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    // One UART receiver feeds both protocols. The binary loader consumes
    // every frame byte, including rejected payloads, before BPM can see it.
    wire bpm_byte_valid;
    wire bpm_parser_clear;

    npu_uart_loader #(
        .CLK_HZ(CLK_HZ),
        .NPU_WEIGHTS_FILE(NPU_WEIGHTS_FILE),
        .NPU_BIASES_FILE(NPU_BIASES_FILE)
    ) npu_loader (
        .clk(clk), .rst(rst),
        .rx_byte(rx_byte), .rx_valid(rx_valid), .rx_error(rx_error),
        .bpm_byte_valid(bpm_byte_valid),
        .bpm_parser_clear(bpm_parser_clear),
        .cnn_id(cnn_id), .cnn_status(cnn_status),
        .cnn_class(cnn_class),
        .cnn_normal(cnn_normal), .cnn_afib(cnn_afib)
    );

    // Parse packets and clear stale readings.
    reg [2:0] parse_state = 0;
    reg [9:0] parse_value = 0;
    reg [7:0] parse_status = 0;

    reg [7:0] display_bpm = 0;
    reg display_valid = 0;
    reg display_held = 0;
    reg [31:0] age_count = 0;

    wire is_decimal =
        (rx_byte >= "0" && rx_byte <= "9");

    always @(posedge clk) begin
        if (rst) begin
            parse_state <= 0;
            parse_value <= 0;
            parse_status <= 0;
            display_bpm <= 0;
            display_valid <= 0;
            display_held <= 0;
            age_count <= 0;
        end else begin
            if (age_count < TIMEOUT_CYCLES)
                age_count <= age_count + 1'b1;

            if (age_count >= TIMEOUT_CYCLES - 1) begin
                display_valid <= 0;
                display_held <= 0;
            end

            if (bpm_parser_clear)
                parse_state <= 0;
            else if (bpm_byte_valid) begin
                // A new B starts a new packet.
                if (rx_byte == "B") begin
                    parse_state <= 1;
                    parse_value <= 0;
                end else begin
                    case (parse_state)
                        1, 2, 3: begin
                            if (is_decimal) begin
                                parse_value <=
                                    (parse_value << 3)
                                    + (parse_value << 1)
                                    + (rx_byte - "0");

                                parse_state <=
                                    parse_state + 1'b1;
                            end else
                                parse_state <= 0;
                        end

                        4: begin
                            if (rx_byte == "V" ||
                                rx_byte == "H" ||
                                rx_byte == "I") begin
                                parse_status <= rx_byte;
                                parse_state <= 5;
                            end else
                                parse_state <= 0;
                        end

                        5: begin
                            parse_state <= 0;

                            if (rx_byte == 8'h0A) begin
                                if (parse_status == "I" &&
                                    parse_value == 0) begin
                                    display_bpm <= 0;
                                    display_valid <= 0;
                                    display_held <= 0;
                                    age_count <= 0;
                                end else if (
                                    (parse_status == "V" ||
                                     parse_status == "H") &&
                                    parse_value >= 1 &&
                                    parse_value <= 255
                                ) begin
                                    display_bpm <=
                                        parse_value[7:0];
                                    display_valid <= 1;
                                    display_held <=
                                        (parse_status == "H");
                                    age_count <= 0;
                                end
                            end
                        end

                        default: parse_state <= 0;
                    endcase
                end
            end
        end
    end

    // Decimal digit to seven-segment pattern.
    function [6:0] decimal_segments;
        input [3:0] digit;
        begin
            case (digit)
                0: decimal_segments = 7'b1000000;
                1: decimal_segments = 7'b1111001;
                2: decimal_segments = 7'b0100100;
                3: decimal_segments = 7'b0110000;
                4: decimal_segments = 7'b0011001;
                5: decimal_segments = 7'b0010010;
                6: decimal_segments = 7'b0000010;
                7: decimal_segments = 7'b1111000;
                8: decimal_segments = 7'b0000000;
                9: decimal_segments = 7'b0010000;
                default:
                    decimal_segments = 7'b1111111;
            endcase
        end
    endfunction

    // Blink the decimal point for a held previous estimate.
    reg [31:0] blink_count = 0;
    reg blink_on = 0;

    always @(posedge clk) begin
        if (rst) begin
            blink_count <= 0;
            blink_on <= 0;
        end else if (
            blink_count == BLINK_HALF_CYCLES - 1
        ) begin
            blink_count <= 0;
            blink_on <= ~blink_on;
        end else
            blink_count <= blink_count + 1'b1;
    end

    // Use the rightmost three digits.
    reg [31:0] scan_count = 0;
    reg [2:0] scan_digit = 0;
    reg scan_pending = 0;

    reg [6:0] selected_segments;
    reg [3:0] selected_decimal;

    always @* begin
        selected_decimal = 0;
        selected_segments = 7'b1111111;

        if (scan_digit < 3) begin
            if (!display_valid)
                selected_segments = 7'b0111111;
            else begin
                case (scan_digit)
                    0: begin
                        selected_decimal =
                            display_bpm % 10;
                        selected_segments =
                            decimal_segments(selected_decimal);
                    end

                    1: if (display_bpm >= 10) begin
                        selected_decimal =
                            (display_bpm / 10) % 10;
                        selected_segments =
                            decimal_segments(selected_decimal);
                    end

                    2: if (display_bpm >= 100) begin
                        selected_decimal =
                            display_bpm / 100;
                        selected_segments =
                            decimal_segments(selected_decimal);
                    end

                    default:
                        selected_segments = 7'b1111111;
                endcase
            end
        end
    end

    // Blank all digits briefly before switching positions.
    always @(posedge clk) begin
        if (rst) begin
            scan_count <= 0;
            scan_digit <= 0;
            scan_pending <= 0;
            seg <= 7'b1111111;
            an <= 8'hFF;
            dp <= 1'b1;
        end else if (scan_count == 0) begin
            an <= 8'hFF;
            seg <= 7'b1111111;
            dp <= 1'b1;
            scan_count <= SCAN_CYCLES - 1;
            scan_pending <= 1;
        end else begin
            scan_count <= scan_count - 1'b1;

            if (scan_pending) begin
                scan_pending <= 0;
                seg <= selected_segments;

                an <= (scan_digit < 3)
                    ? ~(8'b00000001 << scan_digit)
                    : 8'hFF;

                dp <= !(scan_digit == 0 &&
                        display_valid &&
                        display_held &&
                        blink_on);

                scan_digit <= scan_digit + 1'b1;
            end
        end
    end

endmodule
