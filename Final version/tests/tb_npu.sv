`timescale 1ns/1ps

module tb_npu;
    reg clk = 0;
    always #5 clk = ~clk;

    reg rst = 1, sample_we = 0, start = 0;
    reg [9:0] sample_addr = 0;
    reg signed [7:0] sample_in = 0;
    wire busy, done, predicted_class;
    wire signed [20:0] normal_score, afib_score;
    reg signed [7:0] samples [0:6399];
    reg signed [20:0] scores [0:19];
    integer frame, index, cycles;

    npu dut (
        .clk(clk), .rst(rst), .sample_we(sample_we), .sample_addr(sample_addr),
        .sample_in(sample_in), .start(start), .busy(busy), .done(done),
        .predicted_class(predicted_class), .normal_score(normal_score),
        .afib_score(afib_score)
    );

    initial begin
        $readmemh("data/samples.mem", samples);
        $readmemh("data/scores.mem", scores);
        repeat (2) @(negedge clk);
        rst = 0;

        for (frame = 0; frame < 10; frame = frame + 1) begin
            for (index = 0; index < 640; index = index + 1) begin
                sample_we = 1;
                sample_addr = index;
                sample_in = samples[frame * 640 + index];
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
            if (!done || busy)
                $fatal(1, "Window %0d did not complete successfully", frame);
            if (normal_score !== scores[2 * frame] ||
                afib_score !== scores[2 * frame + 1] ||
                predicted_class !== (scores[2 * frame + 1] > scores[2 * frame]))
                $fatal(1, "Window %0d: RTL %0d, %0d versus reference %0d, %0d",
                       frame, normal_score, afib_score,
                       scores[2 * frame], scores[2 * frame + 1]);

            $display("PASS window %0d: %0d %0d, class %0d, %0d compute cycles",
                     frame, normal_score, afib_score, predicted_class, cycles);
        end
        $finish;
    end
endmodule
