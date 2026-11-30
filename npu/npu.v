module npu (
    input wire clk,
    input wire rst,
    input wire sample_we,
    input wire [9:0] sample_addr,
    input wire signed [7:0] sample_in,
    input wire start,
    output wire busy,
    output reg done,
    output reg predicted_class,
    output reg signed [20:0] normal_score,
    output reg signed [20:0] afib_score
);
    `include "data/quant_params.vh"

    localparam [1:0] CONV1 = 2'd0, CONV2 = 2'd1, LINEAR = 2'd2;
    localparam [2:0] IDLE = 3'd0, LOAD_BIAS = 3'd1, READ_PAIR = 3'd2,
                     ACCUMULATE = 3'd3, CAPTURE = 3'd4;

    reg signed [7:0] input_window [0:639];
    reg signed [7:0] pooled [0:2559];
    reg signed [7:0] features [0:15];
    reg signed [7:0] weights [0:711];
    reg signed [20:0] biases [0:25];

    initial begin
        $readmemh("data/weights.mem", weights);
        $readmemh("data/biases.mem", biases);
    end

    reg [2:0] state;
    reg [1:0] layer;
    reg [9:0] position;
    reg [3:0] out_channel;
    reg [2:0] in_channel;
    reg [3:0] tap;
    reg signed [7:0] activation;
    reg signed [7:0] weight;

    integer time_index;
    integer source_addr;
    integer weight_addr;
    integer bias_addr;
    integer pool_addr;

    // Allocate five consecutive weights per input channel, then advance
    // input channel within the selected output filter.
    always @* begin
        time_index = 0;
        source_addr = 0;
        weight_addr = 0;
        bias_addr = 0;
        pool_addr = out_channel * 320 + (position >> 1);
        case (layer)
            CONV1: begin
                time_index = $signed({1'b0, position})
                           + ($signed({1'b0, tap}) * 8) - 16;
                source_addr = time_index;
                weight_addr = out_channel * 5 + tap;
                bias_addr = out_channel;
            end
            CONV2: begin
                time_index = $signed({1'b0, position})
                           + ($signed({1'b0, tap}) * 16) - 32;
                source_addr = in_channel * 320 + time_index;
                weight_addr = 40 + out_channel * 40 + in_channel * 5 + tap;
                bias_addr = 8 + out_channel;
            end
            LINEAR: begin
                source_addr = tap;
                weight_addr = 680 + out_channel * 16 + tap;
                bias_addr = 24 + out_channel;
            end
            default: begin end
        endcase
    end

    wire last_term = (layer == CONV1 && tap == 4)
                  || (layer == CONV2 && in_channel == 7 && tap == 4)
                  || (layer == LINEAR && tap == 15);

    wire signed [20:0] acc;
    wire signed [20:0] bias = biases[bias_addr];

    mac shared_mac (
        .clk(clk), .rst(rst),
        .load_bias(state == LOAD_BIAS),
        .acc_en(state == ACCUMULATE),
        .activation(activation), .weight(weight), .bias(bias), .acc(acc)
    );

    // ReLU stays wide. Requantize after taking each max-pool pair, or
    // after accumulating the 320 ReLU values for a Conv2 channel.
    wire [20:0] relu_value = acc[20] ? 21'd0 : acc;
    reg [20:0] first_of_pair;
    wire [20:0] max_pair = first_of_pair > relu_value ? first_of_pair : relu_value;
    wire [31:0] pooled_code =
        ({11'd0, max_pair} + ((32'd1 << CONV1_SHIFT) >> 1)) >> CONV1_SHIFT;

    reg [31:0] channel_sum;
    wire [31:0] final_sum = channel_sum + {11'd0, relu_value};
    wire [31:0] feature_code = (final_sum + GAP_DIVISOR / 2) / GAP_DIVISOR;

    assign busy = state != IDLE;

    always @(posedge clk) begin
        if (!rst && sample_we && !busy && sample_addr < 640)
            input_window[sample_addr] <= sample_in;

        if (state == READ_PAIR && !rst) begin
            weight <= weights[weight_addr];
            case (layer)
                CONV1: activation <= (time_index < 0 || time_index >= 640)
                                   ? 8'sd0 : input_window[source_addr];
                CONV2: activation <= (time_index < 0 || time_index >= 320)
                                   ? 8'sd0 : pooled[source_addr];
                LINEAR: activation <= features[source_addr];
                default: activation <= 8'sd0;
            endcase
        end

        if (rst) begin
            state <= IDLE;
            layer <= CONV1;
            position <= 0;
            out_channel <= 0;
            in_channel <= 0;
            tap <= 0;
            first_of_pair <= 0;
            channel_sum <= 0;
            done <= 0;
            predicted_class <= 0;
            normal_score <= 0;
            afib_score <= 0;
        end else begin
            done <= 0;
            case (state)
                IDLE: begin
                    if (start) begin
                        layer <= CONV1;
                        position <= 0;
                        out_channel <= 0;
                        channel_sum <= 0;
                        state <= LOAD_BIAS;
                    end
                end
                LOAD_BIAS: begin
                    tap <= 0;
                    in_channel <= 0;
                    state <= READ_PAIR;
                end
                READ_PAIR: state <= ACCUMULATE;
                ACCUMULATE: begin
                    if (last_term) begin
                        state <= CAPTURE;
                    end else begin
                        if (layer == CONV2 && tap == 4) begin
                            tap <= 0;
                            in_channel <= in_channel + 1'b1;
                        end else begin
                            tap <= tap + 1'b1;
                        end
                        state <= READ_PAIR;
                    end
                end
                CAPTURE: begin
                    case (layer)
                        CONV1: begin
                            if (!position[0])
                                first_of_pair <= relu_value;
                            else
                                pooled[pool_addr] <= pooled_code > 127
                                                     ? 8'sd127 : pooled_code[7:0];

                            if (position == 639) begin
                                position <= 0;
                                if (out_channel == 7) begin
                                    layer <= CONV2;
                                    out_channel <= 0;
                                end else begin
                                    out_channel <= out_channel + 1'b1;
                                end
                            end else begin
                                position <= position + 1'b1;
                            end
                            state <= LOAD_BIAS;
                        end
                        CONV2: begin
                            if (position == 319) begin
                                features[out_channel] <= feature_code > 127
                                                       ? 8'sd127 : feature_code[7:0];
                                channel_sum <= 0;
                                position <= 0;
                                if (out_channel == 15) begin
                                    layer <= LINEAR;
                                    out_channel <= 0;
                                end else begin
                                    out_channel <= out_channel + 1'b1;
                                end
                            end else begin
                                channel_sum <= final_sum;
                                position <= position + 1'b1;
                            end
                            state <= LOAD_BIAS;
                        end
                        LINEAR: begin
                            if (out_channel == 0) begin
                                normal_score <= acc;
                                out_channel <= 1;
                                state <= LOAD_BIAS;
                            end else begin
                                afib_score <= acc;
                                predicted_class <= acc > normal_score;
                                done <= 1;
                                state <= IDLE;
                            end
                        end
                        default: state <= IDLE;
                    endcase
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
