`timescale 1ns/1ps
module tb_max30102_raw;
    reg clk=0, reset=0;
    always #5 clk=~clk;
    tri1 scl,sda;
    reg sda_low=0, scl_low=0;
    assign sda=sda_low ? 1'b0 : 1'bz;
    assign scl=scl_low ? 1'b0 : 1'bz;
    wire [15:0] led;
    // Keep the actual 80-kHz bus timing; shorten software delays only.
    max30102_raw_top #(.CLK_HZ(1000000)) dut
        (.clk(clk),.reset(reset),.scl(scl),.sda(sda),.led(led));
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
    reg [17:0] red_value,ir_value;
    reg [5:0] red_bar,ir_bar;
    reg [15:0] expected_led;
    initial begin
        restart(); stretch_once=1; setup_sensor(-1,-1);
        // Empty FIFO must not produce a fabricated sample.
        reg_read(8'h04,3,0); #10000;
        if(led!==16'h8000) $fatal(1,"Empty FIFO generated data");
        for(i=0;i<70;i=i+1) begin
            case(i%4)
                0: begin red_value=500; ir_value=10000; red_bar=0; ir_bar=7; end
                1: begin red_value=10000; ir_value=150000; red_bar=7; ir_bar=63; end
                2: begin red_value=150000; ir_value=260000; red_bar=63; ir_bar=63; end
                3: begin red_value=260000; ir_value=500; red_bar=63; ir_bar=0; end
            endcase
            // Include pointer wrap-around at 31 -> 0.
            reg_read(8'h04,3,(((i+1)&31)<<16)|(i&31));
            // Nonzero unused bits exercise masking to 18 bits per channel.
            reg_read(8'h07,6,{6'b111111,red_value,6'b101010,ir_value});
            #10000;
            expected_led={1'b1,1'b0,1'(((i+1)/32)%2),
                         1'(i%4>=2),ir_bar,red_bar};
            if(led!==expected_led)
                $fatal(1,"Sample %0d expected LEDs %h got %h",i,expected_led,led);
        end
        passed=passed+1;
        $display("PASS %0d: init/readback, 70 paired samples, FIFO wrap, bars, saturation, activity, stretching",passed);

        restart(); reg_read(8'hFF,1,48'h33); expect_error();
        restart(); setup_sensor(8,-1); expect_error();
        restart(); setup_sensor(-1,7); expect_error();
        restart(); setup_sensor(-1,-1);
        reg_read(8'h04,3,48'h000100); expect_error();

        restart(); setup_sensor(-1,-1);
        fork : no_samples
            begin forever reg_read(8'h04,3,0); end
            begin wait(led[14]); #2000000; end
        join_any
        disable no_samples;
        sda_low=0; expect_error();

        // Simulate reset interrupting a slave that held SDA low.
        restart(); sda_low=1;
        repeat(9) begin @(posedge scl); @(negedge scl); end
        #100; sda_low=0; stop_bus();
        setup_sensor(-1,-1);
        reg_read(8'h04,3,48'h010000);
        reg_read(8'h07,6,{24'd10000,24'd150000}); #10000;
        if(led!==16'h8FC7) $fatal(1,"Recovery did not restore sampling: %h",led);
        passed=passed+1; $display("PASS %0d: nine-clock bus recovery and reset/retry",passed);

        restart(); sda_low=1; wait(led[14]); #10000;
        if(dut.bus.scl_low || dut.bus.sda_low) $fatal(1,"Stuck bus not released");
        sda_low=0; expect_error();
        restart(); scl_low=1; wait(led[14]); #10000;
        if(dut.bus.scl_low || dut.bus.sda_low) $fatal(1,"Stuck SCL not released");
        scl_low=0; expect_error();
        $display("ALL %0d TESTS PASSED",passed); $finish;
    end
    initial begin #500000000; $fatal(1,"Test timed out"); end
endmodule
