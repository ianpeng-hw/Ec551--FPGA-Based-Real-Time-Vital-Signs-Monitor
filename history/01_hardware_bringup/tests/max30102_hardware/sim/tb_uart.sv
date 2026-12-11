`timescale 1ns/1ps
module tb_uart;
    reg clk=0, rst=0, valid=0;
    reg [17:0] red=0,ir=0;
    always #5 clk=~clk;
    wire tx, overrun;
    max30102_csv_uart dut(.clk(clk),.rst(rst),.sample_valid(valid),
                           .red(red),.ir(ir),.tx(tx),.overrun(overrun));
    integer file_out;
    task push(input reg[17:0] r,input reg[17:0] i);
        begin @(negedge clk); red=r; ir=i; valid=1; @(negedge clk); valid=0; end
    endtask
    task restart;
        begin rst=1; repeat(5) @(negedge clk); rst=0; #100; end
    endtask
    task read_byte(output reg[7:0] b);
        integer j;
        begin
            @(negedge tx); #4340;
            if(tx!==0) $fatal(1,"UART start bit invalid");
            for(j=0;j<8;j=j+1) begin #8680; b[j]=tx; end
            #8680; if(tx!==1) $fatal(1,"UART stop bit invalid");
        end
    endtask
    task expect_line(input string expected);
        reg[7:0] b;
        integer j;
        begin
            for(j=0;j<=expected.len();j=j+1) begin
                read_byte(b);
                if(b!==((j==expected.len()) ? 8'h0A : expected[j])) $fatal(1,"UART byte %0d expected %h got %h",j,expected[j],b);
                $fwrite(file_out,"%c",b);
            end
            #10000;
        end
    endtask
    initial begin
        file_out=$fopen("uart_frames.txt","w");
        if(file_out==0) $fatal(1,"Cannot create UART output file");
        restart();
        fork push(0,18'h3FFFF); expect_line("P,0000,00000,3FFFF"); join
        fork push(18'h12345,18'h23456); expect_line("P,0001,12345,23456"); join
        if(overrun) $fatal(1,"Unexpected overrun");
        $display("PASS UART boundary values and 115200 8N1 decoding");

        restart();
        fork
            begin push(18'd1234,18'd5678); #100000; push(18'd99999,18'd88888); end
            expect_line("P,0000,004D2,0162E");
        join
        if(!overrun) $fatal(1,"Overrun must be reported");
        fork push(18'd42,18'd43); expect_line("P,0002,0002A,0002B"); join
        $display("PASS overload flags a loss without corrupting the current frame");

        push(18'd111,18'd222); #50000; restart();
        if(tx!==1 || overrun!==0) $fatal(1,"Reset must idle TX and clear error");
        fork push(18'd1,18'd2); expect_line("P,0000,00001,00002"); join
        $display("PASS reset and clean restart");
        $fclose(file_out); $finish;
    end
    initial begin #30000000; $fatal(1,"UART test timeout"); end
endmodule
