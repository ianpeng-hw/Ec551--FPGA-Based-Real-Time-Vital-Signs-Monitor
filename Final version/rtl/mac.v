module mac (
    input wire clk,
    input wire rst,
    input wire load_bias,
    input wire acc_en,
    input wire signed [7:0] activation,
    input wire signed [7:0] weight,
    input wire signed [20:0] bias,
    output reg signed [20:0] acc
);
    wire signed [15:0] product;
    assign product = activation * weight;

    always @(posedge clk) begin
        if (rst)
            acc <= 21'sd0;
        else if (load_bias)
            acc <= bias;
        else if (acc_en)
            acc <= acc + product;
    end
endmodule
