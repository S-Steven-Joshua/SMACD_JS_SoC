// Pin-level testbench for chip_top. The same file runs on the RTL and on the
// post-layout netlist, because it only uses the chip pads.
// Program (same as soc_tb.sv): start PWM and both timers, wait for a UART word
// on rx, load it from the mailbox and send it back on tx.
`timescale 1ns/1ps
`default_nettype none

module chip_tb;

    localparam real    HALF   = 14.286;          // 35 MHz clock
    localparam integer BIT    = 304;             // clocks per UART bit
    localparam [31:0]  RXWORD = 32'hDEADBEEF;

    reg        clk   = 1'b0;
    reg        rst_n = 1'b0;
    reg        rx    = 1'b1;
    reg        wr    = 1'b0;
    reg  [7:0] data  = 8'h00;

    wire       clk_PAD   = clk;
    wire       rst_n_PAD = rst_n;
    wire [9:0] input_PAD = {wr, data, rx};
    wire [7:0] out;                              // {000, wave2, wave1, wave, ready, tx}
    wire [7:0] bidir_PAD;
    wire [7:0] analog_PAD;

    chip_top dut (
        .clk_PAD    (clk_PAD),
        .rst_n_PAD  (rst_n_PAD),
        .input_PAD  (input_PAD),
        .output_PAD (out),
        .bidir_PAD  (bidir_PAD),
        .analog_PAD (analog_PAD)
    );

`ifdef SDF_FILE
    initial $sdf_annotate(`SDF_FILE, dut);
`endif

    always #(HALF) clk = ~clk;

    // Sample all outputs 1 ns before the next rising edge, and log them
    reg  [7:0] s = 8'hxx;
    reg        tracing = 1'b0;
    integer    trace, cycles = 0, xcount = 0, errors = 0;
    integer    n_pwm = 0, n_t1 = 0, n_t2 = 0;
    real       t_clk = 0.0, delay = 0.0;

    always @(posedge clk) begin
        #(2.0*HALF - 1.0);
        s = out;
        if (tracing) begin
            cycles = cycles + 1;
            $fdisplay(trace, "%b", s);
            if ((^s) === 1'bx) xcount = xcount + 1;
        end
    end

    always @(posedge clk) t_clk = $realtime;
    always @(out[2]) if (tracing && ($realtime - t_clk) > delay) delay = $realtime - t_clk;
    always @(posedge out[2]) if (tracing) n_pwm = n_pwm + 1;
    always @(posedge out[3]) if (tracing) n_t1  = n_t1 + 1;
    always @(posedge out[4]) if (tracing) n_t2  = n_t2 + 1;

    task send_byte(input [7:0] b);
    begin
        @(posedge clk);
        while (s[1] !== 1'b1) @(posedge clk);
        @(negedge clk); data = b; wr = 1'b1;
        @(negedge clk); wr = 1'b0; data = 8'h00;
    end
    endtask

    task send_instr(input [31:0] w);
    begin
        send_byte(w[31:24]); send_byte(w[23:16]); send_byte(w[15:8]); send_byte(w[7:0]);
    end
    endtask

    integer r;
    task rx_byte(input [7:0] b);
    begin
        rx = 1'b0; repeat (BIT) @(negedge clk);
        for (r = 0; r < 8; r = r + 1) begin
            rx = b[r]; repeat (BIT) @(negedge clk);
        end
        rx = 1'b1; repeat (BIT) @(negedge clk);
    end
    endtask

    integer t;
    task tx_byte(output [7:0] b);
    begin
        while (s[0] !== 1'b0) @(posedge clk);
        repeat (BIT + BIT/2) @(posedge clk);
        for (t = 0; t < 8; t = t + 1) begin
            b[t] = s[0]; repeat (BIT) @(posedge clk);
        end
        if (s[0] !== 1'b1) begin
            $display("FAIL : tx stop bit"); errors = errors + 1;
        end
    end
    endtask

    task check(input [8*32-1:0] name, input ok);
    begin
        if (ok === 1'b1) $display("PASS : %0s", name);
        else begin $display("FAIL : %0s", name); errors = errors + 1; end
    end
    endtask

    reg [31:0] txword;
    reg [8*256-1:0] fname;

    initial begin
        if (!$value$plusargs("trace=%s", fname)) fname = "trace.txt";
        trace = $fopen(fname, "w");
        if ($value$plusargs("vcd=%s", fname)) begin
            $dumpfile(fname);
            $dumpvars(1, chip_tb);
        end

        repeat (10) @(negedge clk);
        rst_n   = 1'b1;
        tracing = 1'b1;

        send_byte(8'd15);
        send_instr(32'h40000537);   // lui  x10, 0x40000
        send_instr(32'h000A05B7);   // lui  x11, 0x000A0
        send_instr(32'h00358593);   // addi x11, x11, 3
        send_instr(32'h00B52423);   // sw   x11, 0x08(x10)   PWM
        send_instr(32'h0C0A05B7);   // lui  x11, 0x0C0A0
        send_instr(32'h00658593);   // addi x11, x11, 6
        send_instr(32'h00B52623);   // sw   x11, 0x0C(x10)   timer 1
        send_instr(32'h0E0005B7);   // lui  x11, 0x0E000
        send_instr(32'h00A58593);   // addi x11, x11, 10
        send_instr(32'h00B52623);   // sw   x11, 0x0C(x10)   timer 2
        send_instr(32'h06052603);   // poll: lw  x12, 0x60(x10)
        send_instr(32'hFE060EE3);   //       beq x12, x0, poll
        send_instr(32'h04052683);   // lw   x13, 0x40(x10)
        send_instr(32'h00D52023);   // sw   x13, 0x00(x10)   UART
        send_instr(32'h00000063);   // end:  beq x0, x0, end
        $display("Program loaded after %0d cycles", cycles);

        repeat (50) @(negedge clk);
        check("tx idles high", s[0] === 1'b1);

        fork
            begin
                rx_byte(RXWORD[31:24]); rx_byte(RXWORD[23:16]);
                rx_byte(RXWORD[15:8]);  rx_byte(RXWORD[7:0]);
            end
            begin
                tx_byte(txword[31:24]); tx_byte(txword[23:16]);
                tx_byte(txword[15:8]);  tx_byte(txword[7:0]);
            end
        join

        $display("Word on tx = %h, pulses pwm=%0d timer1=%0d timer2=%0d",
                 txword, n_pwm, n_t1, n_t2);
        check("tx returned the rx word", txword === RXWORD);
        check("PWM is running",     n_pwm > 10);
        check("timer 1 is running", n_t1 > 10);
        check("timer 2 is running", n_t2 > 10);
        check("no unknown outputs", xcount == 0);
        check("spare pads are low", s[7:5] === 3'b000);
        $display("Cycles compared = %0d, unknown samples = %0d", cycles, xcount);
        $display("CLOCK_TO_PAD_DELAY_NS %0.3f", delay);
        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d CHECKS FAILED", errors);
        $fclose(trace);
        $finish;
    end

    initial begin
        repeat (60000) @(posedge clk);
        $display("FAIL : timeout, last outputs = %b", s);
        $finish;
    end

endmodule
`default_nettype wire
