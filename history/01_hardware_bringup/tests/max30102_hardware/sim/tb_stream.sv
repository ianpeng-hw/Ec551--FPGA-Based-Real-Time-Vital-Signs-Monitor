`timescale 1ns/1ps
module tb_stream;
    reg clk=0, reset=0;
    always #5 clk=~clk;
    tri1 scl,sda;
    reg sda_low=0, scl_low=0;
    assign sda=sda_low ? 1'b0 : 1'bz;
    assign scl=scl_low ? 1'b0 : 1'bz;
    wire [15:0] led;
    // Use the real 100-MHz clock parameters and approximately 80-kHz I2C timing.
    wire uart_tx;
    max30102_stream_top dut
        (.clk(clk),.reset(reset),.scl(scl),.sda(sda),.led(led),.uart_tx(uart_tx));
    integer passed=0, i;
    reg monitor=0, stretch_once=0;
    time last_rise=0,last_fall=0;
    always @(posedge scl) begin
        if(monitor && last_fall!=0 && $time-last_fall<4700)
            $fatal(1,"SCL low too short: %0t",$time-last_fall);
        last_rise=$time;
    end
    always @(negedge scl) begin
        if(monitor && last_rise!=0 && $time-last_rise<4000)
            $fatal(1,"SCL high too short: %0t",$time-last_rise);
        last_fall=$time;
    end
    task start_bus;
        begin @(negedge sda); while(scl!==1) @(negedge sda); end
    endtask
    task stop_bus;
        begin @(posedge sda); while(scl!==1) @(posedge sda); end
    endtask
    task receive_byte(output reg [7:0] value);
        integer b;
        begin for(b=7;b>=0;b=b-1) begin @(posedge scl); #1; value[b]=sda; end end
    endtask
    task ack(input bit yes);
        begin
            @(negedge scl); #100; sda_low=yes;
            if(stretch_once) begin
                stretch_once=0; scl_low=1; #17000; scl_low=0;
            end
            @(posedge scl); @(negedge scl); #100; sda_low=0;
        end
    endtask
    task send_byte(input reg [7:0] value, input bit final_byte);
        integer b;
        begin
            for(b=7;b>=0;b=b-1) begin
                sda_low=!value[b]; @(posedge scl); @(negedge scl); #100;
            end
            sda_low=0; @(posedge scl); #1;
            if(sda!==final_byte) $fatal(1,"Wrong master ACK/NACK, final=%b",final_byte);
            @(negedge scl); #100;
        end
    endtask
    task reg_read(input reg [7:0] address,input integer count,input reg [47:0] value);
        reg [7:0] got;
        integer n;
        begin
            start_bus(); receive_byte(got);
            if(got!==8'hAE) $fatal(1,"Bad write address %h",got); ack(1);
            receive_byte(got);
            if(got!==address) $fatal(1,"Expected read register %h, got %h",address,got); ack(1);
            start_bus(); receive_byte(got);
            if(got!==8'hAF) $fatal(1,"Bad read address %h",got); ack(1);
            for(n=count-1;n>=0;n=n-1) send_byte(value >> (8*n),n==0);
            stop_bus();
        end
    endtask
    task reg_write(input reg [7:0] address,input reg [7:0] value,input bit reject);
        reg [7:0] got;
        begin
            start_bus(); receive_byte(got);
            if(got!==8'hAE) $fatal(1,"Bad write address"); ack(1);
            receive_byte(got);
            if(got!==address) $fatal(1,"Expected write register %h got %h",address,got); ack(1);
            receive_byte(got);
            if(got!==value) $fatal(1,"Register %h expected %h got %h",address,value,got);
            ack(!reject); stop_bus();
        end
    endtask
    task restart;
        begin
            monitor=0; reset=1; sda_low=0; scl_low=0; stretch_once=0;
            repeat(10) @(negedge clk); reset=0;
            last_rise=0; last_fall=0; monitor=1;
        end
    endtask
    task setup_sensor(input integer bad_write,input integer bad_read);
        reg [15:0] settings[0:10];
        integer j;
        begin : sequence_body
            settings[0]=16'h0983; settings[1]=16'h0200; settings[2]=16'h0300;
            settings[3]=16'h0400; settings[4]=16'h0500; settings[5]=16'h0600;
            settings[6]=16'h080F; settings[7]=16'h0A27; settings[8]=16'h0C1F;
            settings[9]=16'h0D1F; settings[10]=16'h0903;
            reg_read(8'hFF,1,48'h15);
            reg_write(8'h09,8'h40,0);
            // Model reset taking two polling attempts.
            reg_read(8'h09,1,48'h40);
            reg_read(8'h09,1,48'h00);
            for(j=0;j<=10;j=j+1) begin
                reg_write(settings[j][15:8],settings[j][7:0],j==bad_write);
                if(j==bad_write) disable sequence_body;
                reg_read(settings[j][15:8],1,(j==bad_read)?48'hFF:{40'd0,settings[j][7:0]});
                if(j==bad_read) disable sequence_body;
            end
            #10000;
            if(led[15]!==1 || led[14]!==0) $fatal(1,"Initialization status wrong: %h",led);
        end
    endtask
    task expect_error;
        begin
            wait(led[14]); #1000000;
            if(led!==16'h4000) $fatal(1,"Expected only error LED, got %h",led);
            if(scl!==1 || sda!==1) $fatal(1,"Bus not released");
            passed=passed+1; $display("PASS %0d: error detected and bus released",passed);
        end
    endtask

    task expect_uart(input string expected);
        reg[7:0] b;
        integer j,k;
        begin
            for(j=0;j<=expected.len();j=j+1) begin
                @(negedge uart_tx); #4340;
                if(uart_tx!==0) $fatal(1,"Invalid UART start");
                for(k=0;k<8;k=k+1) begin #8680; b[k]=uart_tx; end
                #8680; if(uart_tx!==1) $fatal(1,"Invalid UART stop");
                if(b!==((j==expected.len()) ? 8'h0A : expected[j])) $fatal(1,"Integration byte %0d: %h != %h",j,b,expected[j]);
            end
        end
    endtask
    initial begin
        restart(); setup_sensor(-1,-1);
        fork : integration
            begin
                reg_read(8'h04,3,48'h010000);
                reg_read(8'h07,6,{24'hFD2345,24'hAA3456});
                reg_read(8'h04,3,48'h020001);
                reg_read(8'h07,6,{24'd10000,24'd150000});
                forever reg_read(8'h04,3,48'h020002);
            end
            begin
                expect_uart("P,0000,12345,23456");
                expect_uart("P,0001,02710,249F0");
                if(led[14]) $fatal(1,"Integration error: sensor=%b UART=%b",dut.sensor.error,dut.overrun);
            end
        join_any
        disable integration;
        $display("PASS physical I2C pins -> RED/IR extraction -> UART pins at 100 MHz");
        $finish;
    end
    initial begin #250000000; $fatal(1,"Integration timeout"); end
endmodule
