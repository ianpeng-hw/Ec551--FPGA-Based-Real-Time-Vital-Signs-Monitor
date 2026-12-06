`timescale 1ns/1ps
// Arithmetic and restart regression for the pipelined NPU. Control-state
// injection isolates the real DUT GAP datapath; the oracle uses unsigned
// division, independently of the DUT's iterative divider implementation.
module tb_npu_timing;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, sample_we = 0, start = 0;
    reg [9:0] sample_addr = 0;
    reg signed [7:0] sample_in = 0;
    wire busy, done, predicted_class;
    wire signed [20:0] normal_score, afib_score;
    reg signed [7:0] samples [0:6399];
    integer cases = 0, k, index, cycles, reset_offset;
    reg [31:0] random_state = 32'h7351cafe;
    reg [31:0] random_sum;
    reg [20:0] random_acc;
    reg [7:0] saved_feature;
    localparam [31:0] DIVISOR = 32'd20480;
    localparam [31:0] HALF_DIVISOR = 32'd10240;

    npu dut (
        .clk(clk), .rst(rst), .sample_we(sample_we), .sample_addr(sample_addr),
        .sample_in(sample_in), .start(start), .busy(busy), .done(done),
        .predicted_class(predicted_class), .normal_score(normal_score),
        .afib_score(afib_score)
    );

    task reset_core;
        begin
            rst = 1;
            sample_we = 0;
            start = 0;
            repeat (2) @(negedge clk);
            if (busy !== 1'b0 || done !== 1'b0 || normal_score !== 21'sd0 ||
                afib_score !== 21'sd0 || predicted_class !== 1'b0)
                $fatal(1, "Reset did not clear NPU interface");
            rst = 0;
        end
    endtask

    task seed_final_capture;
        input [31:0] sum_before_last;
        input [20:0] last_acc;
        begin
            @(negedge clk);
            dut.state = dut.CAPTURE;
            dut.layer = dut.CONV2;
            dut.position = 319;
            dut.out_channel = 3;
            dut.channel_sum = sum_before_last;
            dut.shared_mac.acc = last_acc;
            // Legal feature outputs are nonnegative INT8, so 0x80 is poison.
            dut.features[3] = 8'h80;
            #1; // Allow combinational busy to reflect the injected state.
        end
    endtask

    task check_gap;
        input [31:0] sum_before_last;
        input [20:0] last_acc;
        reg [31:0] last_relu, final_sum, rounded_sum, quotient;
        reg [7:0] expected;
        integer elapsed;
        begin
            last_relu = last_acc[20] ? 32'd0 : {11'd0, last_acc};
            // Each assignment deliberately preserves the original RTL's
            // unsigned 32-bit wrapping before division, even beyond the
            // reachable 320 * (2^20 - 1) activation-sum bound.
            final_sum = sum_before_last + last_relu;
            rounded_sum = final_sum + HALF_DIVISOR;
            quotient = rounded_sum / DIVISOR;
            expected = quotient > 32'd127 ? 8'd127 : quotient[7:0];
            seed_final_capture(sum_before_last, last_acc);
            elapsed = 0;
            while (dut.features[3] === 8'h80 && elapsed < 64) begin
                if (busy !== 1'b1 || done !== 1'b0)
                    $fatal(1, "GAP stage dropped busy or raised done early");
                @(negedge clk);
                elapsed = elapsed + 1;
            end
            if (elapsed >= 64 || dut.features[3] !== expected)
                $fatal(1, "GAP mismatch: sum=%h acc=%h expected=%0d actual=%0d cycles=%0d",
                    sum_before_last, last_acc, expected, dut.features[3], elapsed);
            if (dut.position !== 10'd0 || dut.channel_sum !== 32'd0 ||
                dut.out_channel !== 4'd4 || dut.layer !== dut.CONV2)
                $fatal(1, "GAP completion did not advance exactly one channel");
            cases = cases + 1;
        end
    endtask

    task reset_in_read_state;
        input [3:0] target_state;
        integer elapsed;
        begin
            start = 1;
            @(negedge clk);
            start = 0;
            elapsed = 0;
            while (dut.state !== target_state && elapsed < 16) begin
                @(negedge clk);
                elapsed = elapsed + 1;
            end
            if (dut.state !== target_state)
                $fatal(1, "Did not reach requested read stage before reset");
            reset_core;
            repeat (4) begin
                @(negedge clk);
                if (busy || done)
                    $fatal(1, "Read pipeline restarted after reset without start");
            end
        end
    endtask

    initial begin
        $readmemh("data/samples.mem", samples);
        repeat (2) @(negedge clk);
        reset_core;

        check_gap(32'd0, 21'd0);
        // Both sides of every nonsaturated rounding boundary and saturation.
        for (k = 1; k <= 129; k = k + 1) begin
            check_gap(k * DIVISOR - HALF_DIVISOR - 1, 21'd0);
            check_gap(k * DIVISOR - HALF_DIVISOR, 21'd0);
            check_gap(k * DIVISOR - HALF_DIVISOR + 1, 21'd0);
        end
        check_gap(32'd334495425, 21'd1048575); // Maximum reachable sum, 320 ReLU values.
        check_gap(32'hffffd7ff, 21'd0);        // One before rounding overflow.
        check_gap(32'hffffd800, 21'd0);        // Rounding wraps to zero.
        check_gap(32'hffffffff, 21'd0);
        check_gap(32'hffffffff, 21'd1);        // Final sum wraps to zero.
        check_gap(32'hfff80000, 21'd1048575);  // Wrap after last ReLU addition.
        check_gap(32'd10240, 21'h1fffff);      // Negative accumulator contributes zero.
        check_gap(32'd0, 21'h100000);          // Most negative accumulator contributes zero.
        for (k = 0; k < 1024; k = k + 1) begin
            random_state = random_state ^ (random_state << 13);
            random_state = random_state ^ (random_state >> 17);
            random_state = random_state ^ (random_state << 5);
            random_sum = random_state;
            random_state = random_state ^ (random_state << 13);
            random_state = random_state ^ (random_state >> 17);
            random_state = random_state ^ (random_state << 5);
            random_acc = random_state[20:0];
            check_gap(random_sum, random_acc);
        end
        $display("PASS GAP: %0d exact rounding, saturation, ReLU and wrap cases", cases);

        // Reset at every cycle through CAPTURE/ROUND/INIT/32 DIVIDE steps/WRITE.
        for (reset_offset = 0; reset_offset < 36; reset_offset = reset_offset + 1) begin
            seed_final_capture(32'd1000000, 21'd500000);
            repeat (reset_offset) @(negedge clk);
            reset_core;
            saved_feature = dut.features[3];
            repeat (40) begin
                @(negedge clk);
                if (busy || done || dut.features[3] !== saved_feature)
                    $fatal(1, "Aborted GAP operation wrote a stale result after reset");
            end
        end
        reset_in_read_state(dut.READ_ADDR);
        reset_in_read_state(dut.READ_PAIR);

        // A full inference after all interruptions checks no stale address,
        // padding flag or divider state contaminates the next request.
        for (index = 0; index < 640; index = index + 1) begin
            sample_we = 1;
            sample_addr = index;
            sample_in = samples[index];
            @(negedge clk);
        end
        sample_we = 0;
        start = 1;
        @(negedge clk);
        start = 0;
        cycles = 0;
        while (!done && cycles < 1000000) begin
            @(negedge clk);
            cycles = cycles + 1;
        end
        if (!done || busy || normal_score !== 21'sd15638 ||
            afib_score !== -21'sd18601 || predicted_class !== 1'b0)
            $fatal(1, "Post-reset reference inference failed: %0d,%0d class%0d",
                normal_score, afib_score, predicted_class);
        @(negedge clk);
        if (done || busy)
            $fatal(1, "Done was not a one-cycle pulse");
        $display("PASS tb_npu_timing: all GAP/read-stage resets and post-reset exact inference (%0d cycles)", cycles);
        $finish;
    end
    initial begin
        #20000000;
        $fatal(1, "NPU timing regression watchdog expired");
    end
endmodule
