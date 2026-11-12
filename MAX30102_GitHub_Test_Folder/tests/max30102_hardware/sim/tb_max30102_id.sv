`timescale 1ns/1ps
module tb_max30102_id;
    reg clk=0, reset=0;
    always #5 clk=~clk;
    tri1 scl, sda;
    reg slave_sda_low=0, slave_scl_low=0;
    assign sda=slave_sda_low ? 1'b0 : 1'bz;
    assign scl=slave_scl_low ? 1'b0 : 1'bz;
    wire [15:0] led;
    max30102_id_top #(.STARTUP_TICKS(8), .TIMEOUT_TICKS(100)) dut
        (.clk(clk),.reset(reset),.scl(scl),.sda(sda),.led(led));

    integer passed=0, starts=0, stops=0;
    reg monitor=0;
    time last_rise=0, last_fall=0;
    always @(negedge sda) if (monitor && scl===1'b1) starts=starts+1;
    always @(posedge sda) if (monitor && scl===1'b1) stops=stops+1;
    always @(posedge scl) begin
        if (monitor && last_fall!=0 && $time-last_fall<4700)
            $fatal(1,"SCL low time below 4.7 us");
        last_rise=$time;
    end
    always @(negedge scl) begin
        if (monitor && last_rise!=0 && $time-last_rise<4000)
            $fatal(1,"SCL high time below 4 us");
        last_fall=$time;
    end

    task start_condition;
        begin
            @(negedge sda);
            while (scl!==1'b1) @(negedge sda);
        end
    endtask
    task stop_condition;
        begin
            @(posedge sda);
            while (scl!==1'b1) @(posedge sda);
        end
    endtask
    task receive_byte(output reg [7:0] value);
        integer i;
        begin
            for(i=7;i>=0;i=i-1) begin
                @(posedge scl); #1; value[i]=sda;
            end
        end
    endtask
    task acknowledge(input reg ack, input reg stretch);
        begin
            @(negedge scl); #100;
            slave_sda_low=ack;
            if(stretch) begin
                slave_scl_low=1;
                #17000;
                slave_scl_low=0;
            end
            @(posedge scl);
            @(negedge scl); #100;
            slave_sda_low=0;
        end
    endtask
    task send_id(input reg [7:0] value);
        integer i;
        begin
            for(i=7;i>=0;i=i-1) begin
                slave_sda_low=!value[i];
                @(posedge scl);
                @(negedge scl); #100;
            end
            slave_sda_low=0;
            @(posedge scl); #1;
            if(sda!==1'b1) $fatal(1,"Master must NACK the final read byte");
            @(negedge scl);
        end
    endtask
    task sensor(input integer reject_byte, input reg [7:0] value, input reg stretch);
        reg [7:0] b;
        begin : response
            start_condition();
            receive_byte(b);
            if(b!==8'hAE) $fatal(1,"Wrong write address: %h",b);
            acknowledge(reject_byte!=1,stretch);
            if(reject_byte==1) begin stop_condition(); disable response; end
            receive_byte(b);
            if(b!==8'hFF) $fatal(1,"Wrong register address: %h",b);
            acknowledge(reject_byte!=2,0);
            if(reject_byte==2) begin stop_condition(); disable response; end
            start_condition();
            receive_byte(b);
            if(b!==8'hAF) $fatal(1,"Wrong read address: %h",b);
            acknowledge(reject_byte!=3,0);
            if(reject_byte==3) begin stop_condition(); disable response; end
            send_id(value);
            stop_condition();
        end
    endtask
    task restart;
        begin
            monitor=0; reset=1;
            slave_sda_low=0; slave_scl_low=0;
            repeat(10) @(negedge clk);
            reset=0;
            starts=0; stops=0; last_rise=0; last_fall=0;
            monitor=1;
        end
    endtask
    task check_result(input reg [15:0] expected, input integer nstarts);
        begin
            wait(dut.finished); #100;
            if(led!==expected) $fatal(1,"LED expected=%h actual=%h",expected,led);
            if(scl!==1'b1 || sda!==1'b1) $fatal(1,"Bus not released after STOP");
            if(starts!=nstarts || stops!=1)
                $fatal(1,"START/STOP counts: %0d/%0d",starts,stops);
            passed=passed+1;
            $display("PASS %0d: LED=%h, START=%0d, STOP=%0d",passed,led,starts,stops);
        end
    endtask
    task run_sensor(input integer reject_byte,input reg [7:0] value,input reg stretch);
        reg [15:0] expected;
        integer nstarts;
        begin
            restart();
            expected=(reject_byte!=0) ? 16'h4000 : ((value==8'h15) ? 16'h8015 : (16'h4000|value));
            nstarts=(reject_byte==1 || reject_byte==2) ? 1 : 2;
            fork
                sensor(reject_byte,value,stretch);
                check_result(expected,nstarts);
            join
        end
    endtask
    task stuck_bus(input reg hold_clock);
        begin
            restart(); monitor=0;
            if(hold_clock) slave_scl_low=1; else slave_sda_low=1;
            wait(dut.finished); #100;
            if(led!==16'h4000 || dut.scl_low!==0 || dut.sda_low!==0)
                $fatal(1,"Stuck bus must time out and release both master outputs");
            passed=passed+1;
            $display("PASS %0d: stuck %s detected",passed,hold_clock?"SCL":"SDA");
            slave_sda_low=0; slave_scl_low=0;
        end
    endtask

    initial begin
        run_sensor(0,8'h15,0);
        run_sensor(1,8'h15,0);
        run_sensor(2,8'h15,0);
        run_sensor(3,8'h15,0);
        run_sensor(0,8'h33,0);
        run_sensor(0,8'h15,1);
        stuck_bus(0);
        stuck_bus(1);
        run_sensor(0,8'h15,0);
        $display("ALL %0d TESTS PASSED",passed);
        $finish;
    end
    initial begin #20000000; $fatal(1,"Testbench timed out"); end
endmodule
