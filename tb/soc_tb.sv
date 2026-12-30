`timescale 1ns/1ps

//============================================================
// Bootloader loads a program that:
//   1. starts the PWM, timer 1 and timer 2
//   2. waits for a 32-bit word from UART rx (peripheral RAM)
//   3. loads that word and sends it out on UART tx
// rx is driven by the testbench, it is NOT connected to tx.
//============================================================

module soc_tb;

    logic clk;
    logic rst;

    logic [7:0] bootloader_data;
    logic       bootloader_write;
    logic       bootloader_ready;
    logic rx;
    logic tx;
    logic wave;     // PWM
    logic wave1;    // timer 1 (normal mode)
    logic wave2;    // timer 2 (square mode)

    // One UART bit = 32 clocks x 2 ns (baud_rate.sv values 31 and 1)
    // For baud_rate.sv values 303 and 18, change 32 to 304
    localparam int BIT_TIME = 304 * 2;

    localparam logic [31:0] RX_WORD = 32'hDEADBEEF;

    logic [31:0] tx_word;       // word received back from tx
    int wave_count  = 0;
    int wave1_count = 0;
    int wave2_count = 0;
    int errors      = 0;


    //========================================================
    // DUT
    //========================================================

    top top1(
        .clk(clk),
        .rst(rst),
        .rx(rx),
        .tx(tx),
        .bootloader_data(bootloader_data),
        .bootloader_write(bootloader_write),
        .bootloader_ready(bootloader_ready),
        .wave(wave),
        .wave1(wave1),
        .wave2(wave2)
    );


    //========================================================
    // Clock, 2 ns period
    //========================================================

    always #1 clk = ~clk;


    //========================================================
    // Count pulses on the three waves
    //========================================================

    always @(posedge wave)  if (!rst) wave_count++;
    always @(posedge wave1) if (!rst) wave1_count++;
    always @(posedge wave2) if (!rst) wave2_count++;


    //========================================================
    // Bootloader: send one byte / one instruction
    //========================================================

    task send_byte(input logic [7:0] data);
    begin
        wait(bootloader_ready == 1'b1);
        @(negedge clk);
        bootloader_data  = data;
        bootloader_write = 1'b1;
        @(negedge clk);
        bootloader_write = 1'b0;
        bootloader_data  = 8'h00;
        wait(bootloader_ready == 1'b0);
    end
    endtask

    task send_instruction(input logic [31:0] instruction);
    begin
        send_byte(instruction[31:24]);
        send_byte(instruction[23:16]);
        send_byte(instruction[15:8]);
        send_byte(instruction[7:0]);
    end
    endtask


    //========================================================
    // External device: drive rx
    //========================================================

    task uart_send_byte(input logic [7:0] data);
    begin
        rx = 1'b0;                              // start bit
        #BIT_TIME;
        for (int i = 0; i < 8; i++) begin       // data, LSB first
            rx = data[i];
            #BIT_TIME;
        end
        rx = 1'b1;                              // stop bit
        #BIT_TIME;
    end
    endtask

    task uart_send_word(input logic [31:0] word);
    begin
        uart_send_byte(word[31:24]);
        uart_send_byte(word[23:16]);
        uart_send_byte(word[15:8]);
        uart_send_byte(word[7:0]);
    end
    endtask


    //========================================================
    // External device: read tx
    //========================================================

    task uart_receive_byte(output logic [7:0] data);
    begin
        @(negedge tx);                          // start bit
        #(BIT_TIME + BIT_TIME/2);               // middle of bit 0
        for (int i = 0; i < 8; i++) begin
            data[i] = tx;
            #BIT_TIME;
        end
        if (tx !== 1'b1) begin                  // stop bit
            $display("FAIL : tx stop bit is not 1");
            errors++;
        end
    end
    endtask

    task uart_receive_word(output logic [31:0] word);
    begin
        uart_receive_byte(word[31:24]);
        uart_receive_byte(word[23:16]);
        uart_receive_byte(word[15:8]);
        uart_receive_byte(word[7:0]);
    end
    endtask


    //========================================================
    // Check
    //========================================================

    task check(input string name, input logic ok);
    begin
        if (ok) $display("PASS : %s", name);
        else begin
            $display("FAIL : %s", name);
            errors++;
        end
    end
    endtask


    //========================================================
    // Main Test
    //========================================================

    initial begin
        $dumpfile("soc_tb.vcd");
        $dumpvars(0, soc_tb);

        clk = 1'b0;
        rst = 1'b1;
        rx  = 1'b1;                             // UART idle
        bootloader_data  = 8'h00;
        bootloader_write = 1'b0;

        #10;
        rst = 1'b0;

        //====================================================
        // NUMBER OF INSTRUCTIONS
        //====================================================

        send_byte(8'd15);

        //====================================================
        // PROGRAM
        //====================================================

        send_instruction(32'h40000537);     // lui  x10, 0x40000

        // PWM: period = 10, duty = 3
        send_instruction(32'h000A05B7);     // lui  x11, 0x000A0
        send_instruction(32'h00358593);     // addi x11, x11, 3
        send_instruction(32'h00B52423);     // sw   x11, 0x08(x10)

        // Timer 1: normal mode
        send_instruction(32'h0C0A05B7);     // lui  x11, 0x0C0A0
        send_instruction(32'h00658593);     // addi x11, x11, 6
        send_instruction(32'h00B52623);     // sw   x11, 0x0C(x10)

        // Timer 2: square mode
        send_instruction(32'h0E0005B7);     // lui  x11, 0x0E000
        send_instruction(32'h00A58593);     // addi x11, x11, 10
        send_instruction(32'h00B52623);     // sw   x11, 0x0C(x10)

        // Wait for UART word, read it from peripheral RAM, send it on tx
        send_instruction(32'h06052603);     // poll: lw  x12, 0x60(x10)
        send_instruction(32'hFE060EE3);     //       beq x12, x0, poll
        send_instruction(32'h04052683);     // lw   x13, 0x40(x10)
        send_instruction(32'h00D52023);     // sw   x13, 0x00(x10)
        send_instruction(32'h00000063);     // end: beq x0, x0, end

        wait(top1.bootloader1.hold == 1'b0);
        $display("CPU STARTED at %0t", $time);

        repeat(50) @(posedge clk);

        //====================================================
        // DRIVE rx AND WATCH tx AT THE SAME TIME
        //====================================================

        $display("Sending %08h on rx", RX_WORD);

        fork
            uart_send_word(RX_WORD);
            uart_receive_word(tx_word);
        join

        //====================================================
        // RESULTS
        //====================================================

        $display("peripheral RAM[0] = %08h", top1.bridge1.ram.ram[0]);
        $display("CPU x13           = %08h", top1.core1.data.r1.register[13]);
        $display("word seen on tx   = %08h", tx_word);
        $display("pulses: pwm=%0d timer1=%0d timer2=%0d",
                 wave_count, wave1_count, wave2_count);

        check("PWM is running",               wave_count  > 10);
        check("timer 1 is running",           wave1_count > 10);
        check("timer 2 is running",           wave2_count > 10);
        check("rx word is in peripheral RAM", top1.bridge1.ram.ram[0] === RX_WORD);
        check("CPU loaded the word",          top1.core1.data.r1.register[13] === RX_WORD);
        check("tx sent the same word",        tx_word === RX_WORD);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d CHECKS FAILED", errors);

        $finish;
    end


    //========================================================
    // TIMEOUT
    //========================================================

    initial begin
        #(BIT_TIME * 200);
        $display("FAIL : timeout, no complete word on tx");
        $finish;
    end

endmodule
