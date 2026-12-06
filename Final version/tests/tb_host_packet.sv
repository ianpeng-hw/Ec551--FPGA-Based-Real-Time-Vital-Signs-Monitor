`timescale 1ns/1ps
// Cross-language golden packet: bytes/CRC generated with Python's binascii,
// rather than the RTL testbench's CRC helper. Run with working directory rtl.
module tb_host_packet;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    reg [7:0] rx_byte = 0;
    reg rx_valid = 0;
    wire [15:0] cnn_id;
    wire [3:0] cnn_status;
    wire cnn_class;
    wire signed [20:0] cnn_normal, cnn_afib;
    reg [7:0] packet [0:647];
    integer i, cycles;
    npu_uart_loader dut (
        .clk(clk), .rst(rst), .rx_byte(rx_byte), .rx_valid(rx_valid),
        .rx_error(1'b0), .bpm_byte_valid(), .bpm_parser_clear(),
        .cnn_id(cnn_id), .cnn_status(cnn_status), .cnn_class(cnn_class),
        .cnn_normal(cnn_normal), .cnn_afib(cnn_afib)
    );
    initial begin
        $readmemh("../tests/data/host_packet.mem", packet);
        repeat (5) @(negedge clk);
        rst = 0;
        for (i = 0; i < 648; i = i + 1) begin
            @(negedge clk);
            rx_byte = packet[i];
            rx_valid = 1;
            @(negedge clk);
            rx_valid = 0;
        end
        cycles = 0;
        while (cnn_status[0] !== 1'b1 && cycles < 1000000) begin
            @(negedge clk);
            cycles = cycles + 1;
        end
        if (cnn_status !== 4'b0001 || cnn_id !== 16'h1234 ||
            cnn_class !== 1'b0 || cnn_normal !== 21'sd15638 ||
            cnn_afib !== -21'sd18601)
            $fatal(1, "Python packet -> RTL mismatch: id=%h status=%h scores=%0d,%0d", cnn_id, cnn_status, cnn_normal, cnn_afib);
        $display("PASS tb_host_packet: Python-generated binary frame -> real NPU -> exact reference scores");
        $finish;
    end
    initial begin
        #10000000;
        $fatal(1, "Python-packet test watchdog timeout");
    end
endmodule
