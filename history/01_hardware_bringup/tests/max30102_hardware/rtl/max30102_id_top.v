`timescale 1ns / 1ps

// Nexys A7-100T: 100 MHz clock, approximately 80 kHz I2C.
// Read MAX30102 PART_ID (register FF) once after startup/reset.
// LED15 = PASS, LED14 = ERROR, LED7:0 = received ID.
// SDA and SCL are open-drain: drive LOW or release, never drive HIGH.
module max30102_id_top #(
    parameter integer TICK_CYCLES   = 250,
    parameter integer STARTUP_TICKS = 40000,
    parameter integer TIMEOUT_TICKS = 4000
)(
    input  wire        clk,
    input  wire        reset,
    inout  wire        scl,
    inout  wire        sda,
    output wire [15:0] led
);

    localparam [5:0]
        POWERUP=0, BUS_FREE=1, START_A=2, START_B=3, START_C=4,
        TX_SETUP=5, TX_HIGH=6, TX_WAIT=7, TX_LOW=8,
        ACK_SETUP=9, ACK_HIGH=10, ACK_WAIT=11, ACK_LOW=12,
        REP_SETUP=13, REP_HIGH=14, REP_WAIT=15,
        REP_START=16, REP_HOLD=17, REP_LOW=18,
        RX_SETUP=19, RX_HIGH=20, RX_WAIT=21, RX_LOW=22,
        NACK_SETUP=23, NACK_HIGH=24, NACK_WAIT=25, NACK_LOW=26,
        STOP_SETUP=27, STOP_HIGH=28, STOP_WAIT=29,
        STOP_RELEASE=30, STOP_DONE=31, FINISHED=32,
        TX_HOLD=33, ACK_HOLD=34, REP_DELAY=35,
        RX_HOLD=36, NACK_HOLD=37, STOP_HOLD=38;

    reg [5:0] state = POWERUP;
    reg [31:0] tick_count = 0;
    reg [31:0] startup_count = 0;
    reg [31:0] timeout_count = 0;
    reg scl_low = 0;
    reg sda_low = 0;
    reg [7:0] tx_byte = 8'hAE;
    reg [7:0] part_id = 0;
    reg [2:0] bit_index = 7;
    reg [1:0] byte_stage = 0;
    reg error = 0;
    reg finished = 0;

    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] scl_sync = 2'b11;
    (* ASYNC_REG = "TRUE" *) reg [1:0] sda_sync = 2'b11;
    wire rst = reset_sync[1];
    wire tick = (tick_count == TICK_CYCLES - 1);

    assign scl = scl_low ? 1'b0 : 1'bz;
    assign sda = sda_low ? 1'b0 : 1'bz;
    wire success = finished && !error && (part_id == 8'h15);
    assign led = {success, error, 6'b000000, part_id};

    // Synchronize external inputs into the 100 MHz clock domain.
    always @(posedge clk) begin
        reset_sync <= {reset_sync[0], reset};
        scl_sync <= {scl_sync[0], scl};
        sda_sync <= {sda_sync[0], sda};
        if (rst || tick)
            tick_count <= 0;
        else
            tick_count <= tick_count + 1;
    end

    // Wait for the actual bus voltage, including clock stretching.
    wire waiting_for_bus =
        ((state == BUS_FREE) && (!scl_sync[1] || !sda_sync[1])) ||
        (((state == TX_WAIT) || (state == ACK_WAIT) ||
          (state == REP_WAIT) || (state == RX_WAIT) ||
          (state == NACK_WAIT) || (state == STOP_WAIT)) && !scl_sync[1]);

    always @(posedge clk) begin
        if (rst) begin
            state <= POWERUP;
            startup_count <= 0;
            timeout_count <= 0;
            scl_low <= 0;
            sda_low <= 0;
            tx_byte <= 8'hAE;
            part_id <= 0;
            bit_index <= 7;
            byte_stage <= 0;
            error <= 0;
            finished <= 0;
        end else if (tick) begin
            if (waiting_for_bus) begin
                if (timeout_count == TIMEOUT_TICKS - 1) begin
                    error <= 1;
                    finished <= 1;
                    scl_low <= 0;
                    sda_low <= 0;
                    state <= FINISHED;
                end else begin
                    timeout_count <= timeout_count + 1;
                end
            end else begin
                timeout_count <= 0;
                case (state)
                    POWERUP: begin
                        if (startup_count == STARTUP_TICKS - 1)
                            state <= BUS_FREE;
                        else
                            startup_count <= startup_count + 1;
                    end
                    BUS_FREE: state <= START_A;

                    // START: SDA falls while SCL remains high.
                    START_A: begin sda_low <= 1; state <= START_B; end
                    START_B: state <= START_C;
                    START_C: begin scl_low <= 1; state <= TX_SETUP; end

                    // Send AE (address + write), FF (register), then AF (read).
                    TX_SETUP: begin
                        sda_low <= !tx_byte[bit_index];
                        state <= TX_HIGH;
                    end
                    TX_HIGH: begin scl_low <= 0; state <= TX_WAIT; end
                    TX_WAIT: state <= TX_HOLD;
                    TX_HOLD: state <= TX_LOW;
                    TX_LOW: begin
                        scl_low <= 1;
                        if (bit_index == 0)
                            state <= ACK_SETUP;
                        else begin
                            bit_index <= bit_index - 1;
                            state <= TX_SETUP;
                        end
                    end

                    // Release SDA so the sensor can acknowledge each byte.
                    ACK_SETUP: begin sda_low <= 0; state <= ACK_HIGH; end
                    ACK_HIGH: begin scl_low <= 0; state <= ACK_WAIT; end
                    ACK_WAIT: begin
                        if (sda_sync[1]) error <= 1;
                        state <= ACK_HOLD;
                    end
                    ACK_HOLD: state <= ACK_LOW;
                    ACK_LOW: begin
                        scl_low <= 1;
                        if (error) begin
                            state <= STOP_SETUP;
                        end else if (byte_stage == 0) begin
                            tx_byte <= 8'hFF;
                            byte_stage <= 1;
                            bit_index <= 7;
                            state <= TX_SETUP;
                        end else if (byte_stage == 1) begin
                            state <= REP_SETUP;
                        end else begin
                            bit_index <= 7;
                            state <= RX_SETUP;
                        end
                    end

                    // Repeated START, without a STOP between write and read.
                    REP_SETUP: begin sda_low <= 0; state <= REP_HIGH; end
                    REP_HIGH: begin scl_low <= 0; state <= REP_WAIT; end
                    REP_WAIT: state <= REP_DELAY;
                    REP_DELAY: state <= REP_START;
                    REP_START: begin sda_low <= 1; state <= REP_HOLD; end
                    REP_HOLD: state <= REP_LOW;
                    REP_LOW: begin
                        scl_low <= 1;
                        tx_byte <= 8'hAF;
                        byte_stage <= 2;
                        bit_index <= 7;
                        state <= TX_SETUP;
                    end

                    // Receive one byte, most significant bit first.
                    RX_SETUP: begin sda_low <= 0; state <= RX_HIGH; end
                    RX_HIGH: begin scl_low <= 0; state <= RX_WAIT; end
                    RX_WAIT: begin
                        part_id[bit_index] <= sda_sync[1];
                        state <= RX_HOLD;
                    end
                    RX_HOLD: state <= RX_LOW;
                    RX_LOW: begin
                        scl_low <= 1;
                        if (bit_index == 0)
                            state <= NACK_SETUP;
                        else begin
                            bit_index <= bit_index - 1;
                            state <= RX_SETUP;
                        end
                    end

                    // NACK terminates the single-byte read.
                    NACK_SETUP: begin sda_low <= 0; state <= NACK_HIGH; end
                    NACK_HIGH: begin scl_low <= 0; state <= NACK_WAIT; end
                    NACK_WAIT: state <= NACK_HOLD;
                    NACK_HOLD: state <= NACK_LOW;
                    NACK_LOW: begin scl_low <= 1; state <= STOP_SETUP; end

                    // STOP: SDA rises while SCL remains high.
                    STOP_SETUP: begin sda_low <= 1; state <= STOP_HIGH; end
                    STOP_HIGH: begin scl_low <= 0; state <= STOP_WAIT; end
                    STOP_WAIT: state <= STOP_HOLD;
                    STOP_HOLD: state <= STOP_RELEASE;
                    STOP_RELEASE: begin sda_low <= 0; state <= STOP_DONE; end
                    STOP_DONE: begin
                        if ((part_id != 8'h15) || !sda_sync[1]) error <= 1;
                        finished <= 1;
                        state <= FINISHED;
                    end
                    FINISHED: begin scl_low <= 0; sda_low <= 0; end
                    default: begin
                        error <= 1;
                        finished <= 1;
                        scl_low <= 0;
                        sda_low <= 0;
                        state <= FINISHED;
                    end
                endcase
            end
        end
    end
endmodule
