`timescale 1ns/1ps
// Self-checking SoC-level testbench for JS-SoC RTL/updated_V3.
// All programs enter through the hardware bootloader; all results are in clock cycles.
// Run:  vvp sim.vvp +test=<1..7>
module tb;
  logic clk = 0, rst = 1, rx = 1, tx;
  logic [7:0] bdata = 0;
  logic bwrite = 0, bready, wave, wave1, wave2;
  always #5 clk = ~clk;

  top dut(.clk(clk), .rst(rst), .rx(rx), .tx(tx), .bootloader_data(bdata),
          .bootloader_write(bwrite), .bootloader_ready(bready),
          .wave(wave), .wave1(wave1), .wave2(wave2));

  integer cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  integer checks = 0, fails = 0;
  task check(input [31:0] got, input [31:0] exp, input [255:0] name);
    begin
      checks = checks + 1;
      if (got !== exp) begin
        fails = fails + 1;
        if (fails < 20) $display("  FAIL %0s got=%08h exp=%08h", name, got, exp);
      end
    end
  endtask

  // ---------------- instruction encoders ----------------
  function [31:0] LUI(input [4:0] rd, input [19:0] i);            LUI  = {i, rd, 7'h37}; endfunction
  function [31:0] OPI(input [2:0] f3, input [4:0] rd, input [4:0] rs1, input [11:0] i); OPI = {i, rs1, f3, rd, 7'h13}; endfunction
  function [31:0] OPR(input [6:0] f7, input [2:0] f3, input [4:0] rd, input [4:0] rs1, input [4:0] rs2); OPR = {f7, rs2, rs1, f3, rd, 7'h33}; endfunction
  function [31:0] LW (input [4:0] rd, input [4:0] rs1, input [11:0] i); LW = {i, rs1, 3'b010, rd, 7'h03}; endfunction
  function [31:0] SW (input [4:0] rs2, input [4:0] rs1, input [11:0] i); SW = {i[11:5], rs2, rs1, 3'b010, i[4:0], 7'h23}; endfunction
  function [31:0] BR (input [2:0] f3, input [4:0] rs1, input [4:0] rs2, input [12:0] i);
    BR = {i[12], i[10:5], rs2, rs1, f3, i[4:1], i[11], 7'h63}; endfunction
  function [31:0] JAL(input [4:0] rd, input [20:0] i); JAL = {i[20], i[10:1], i[11], i[19:12], rd, 7'h6f}; endfunction
  function [31:0] JALR(input [4:0] rd, input [4:0] rs1, input [11:0] i); JALR = {i, rs1, 3'b000, rd, 7'h67}; endfunction
  localparam [31:0] SELF = 32'h0000_0063, NOP = 32'h0000_0013;

  // ---------------- program buffer and boot ----------------
  reg [31:0] prog [0:31];
  integer n, i, j, k, t_rel, t_run;
  task P(input [31:0] w); begin prog[n] = w; n = n + 1; end endtask

  task send_byte(input [7:0] b);
    begin
      @(negedge clk); while (!bready) @(negedge clk);
      bdata = b; bwrite = 1; @(negedge clk); bwrite = 0;
    end
  endtask

  task boot;
    integer q;
    begin
      rst = 1; bwrite = 0; rx = 1; repeat (4) @(negedge clk);
      rst = 0; t_rel = cyc;
      send_byte(n[7:0]);
      for (q = 0; q < n; q = q + 1) begin
        send_byte(prog[q][31:24]); send_byte(prog[q][23:16]);
        send_byte(prog[q][15:8]);  send_byte(prog[q][7:0]);
      end
      while (dut.stall) @(negedge clk);
      t_run = cyc;
    end
  endtask

  function [31:0] R(input integer r); R = dut.core1.data.r1.register[r]; endfunction

  // ---------------- UART host model ----------------
  integer bitt = 304;
  task host_tx(input [7:0] b);
    integer q;
    begin
      rx = 0; repeat (bitt) @(posedge clk);
      for (q = 0; q < 8; q = q + 1) begin rx = b[q]; repeat (bitt) @(posedge clk); end
      rx = 1; repeat (bitt) @(posedge clk);
    end
  endtask
  task host_tx_word(input [31:0] w);
    begin host_tx(w[31:24]); host_tx(w[23:16]); host_tx(w[15:8]); host_tx(w[7:0]); end
  endtask

  reg [7:0] host_mem [0:63]; integer host_n = 0; integer hq;
  reg [7:0] hb;
  integer first_start = -1, last_stop = -1;
  always begin
    @(negedge tx);
    if (!rst) begin
      if (first_start < 0) first_start = cyc;
      repeat (152) @(posedge clk);
      for (hq = 0; hq < 8; hq = hq + 1) begin repeat (304) @(posedge clk); hb[hq] = tx; end
      repeat (304) @(posedge clk);
      if (tx !== 1'b1) $display("  TX framing error");
      host_mem[host_n] = hb; host_n = host_n + 1; last_stop = cyc;
    end
  end

  // ---------------- transaction monitors ----------------
  integer n_push = 0, n_drop = 0, first_drop = -1, t_push = -1;
  integer lat_pwm = -1, lat_tim = -1, lat_uart = -1, tp_pwm = 0, tp_tim = 0, tp_uart = 0;
  integer n_done = 0;
  always @(negedge clk) if (!rst) begin
    if (dut.memwrite && dut.bridge1.apb_range) begin
      if (dut.bridge1.apb_write) begin
        n_push = n_push + 1;
        if (dut.data_add[4:2] <= 1) tp_uart = cyc;
        else if (dut.data_add[4:2] == 2) tp_pwm = cyc;
        else tp_tim = cyc;
      end else begin
        n_drop = n_drop + 1;
        if (first_drop < 0) first_drop = n_push + n_drop;   // 1-based index of first lost store
      end
    end
    if (dut.bridge1.fifo_master1.master1.penable && dut.bridge1.fifo_master1.master1.pready) n_done = n_done + 1;
    if (dut.bridge1.fifo_master1.master1.apb_slave_pwm1.pwrite_en   && lat_pwm  < 0) lat_pwm  = cyc - tp_pwm;
    if (dut.bridge1.fifo_master1.master1.apb_slave_timer1.pwrite_en && lat_tim  < 0) lat_tim  = cyc - tp_tim;
    if (dut.bridge1.fifo_master1.master1.apb_slave_uart1.pwrite_en  && lat_uart < 0) lat_uart = cyc - tp_uart;
  end
  task clear_mon; begin n_push = 0; n_drop = 0; first_drop = -1; n_done = 0; end endtask

  task measure(input integer sel, output integer hi, output integer lo);
    integer a, b, c;
    begin
      case (sel) 0: @(posedge wave); 1: @(posedge wave1); default: @(posedge wave2); endcase
      a = cyc;
      case (sel) 0: @(negedge wave); 1: @(negedge wave1); default: @(negedge wave2); endcase
      b = cyc;
      case (sel) 0: @(posedge wave); 1: @(posedge wave1); default: @(posedge wave2); endcase
      c = cyc; hi = b - a; lo = c - b;
    end
  endtask

  // ---------------- tests ----------------
  integer hi, lo, test, seed = 32'h5AC0;
  reg [31:0] a, b, w; reg [11:0] im; reg [4:0] sh; reg [19:0] u1, u2; reg [11:0] l1, l2;
  integer t0, spacing, ok;

  initial begin
    if (!$value$plusargs("test=%d", test)) test = 1;
    case (test)
    // 1: the 22-instruction integration program from the project's SoC_V3 testbench
    1: begin
      n = 0;
      P(32'h40000537); P(32'h486925B7); P(32'h12158593); P(32'h00B52023); P(32'h00850513); P(32'h000A05B7);
      P(32'h00358593); P(32'h00B52023); P(32'h00450513); P(32'h0C0A05B7); P(32'h00658593); P(32'h00B52023);
      P(32'h0E0005B7); P(32'h00A58593); P(32'h00B52023); P(32'h00F00093); P(32'h01400113); P(32'h002081B3);
      P(32'h40118233); P(32'h004182B3); P(32'hFF628313); P(32'h00000063);
      boot; $display("BOOT n=%0d cycles=%0d", n, t_run - t_rel);
      for (i = 0; i < 22; i = i + 1) check(dut.imem1.ram[i], prog[i], "imem");
      repeat (60) @(negedge clk);
      check(R(1), 15, "x1"); check(R(2), 20, "x2"); check(R(3), 35, "x3");
      check(R(4), 20, "x4"); check(R(5), 55, "x5"); check(R(6), 45, "x6");
      measure(0, hi, lo); $display("PWM hi=%0d lo=%0d", hi, lo); check(hi, 3, "pwm hi"); check(lo, 7, "pwm lo");
      measure(1, hi, lo); $display("TIMER pulse hi=%0d lo=%0d", hi, lo);
      measure(2, hi, lo); $display("TIMER square hi=%0d lo=%0d", hi, lo); check(hi, 11, "sq hi"); check(lo, 11, "sq lo");
      while (host_n < 4) @(negedge clk);
      check({host_mem[0], host_mem[1], host_mem[2], host_mem[3]}, 32'h48692121, "uart word");
      $display("UART word=%c%c%c%c span_cycles=%0d", host_mem[0], host_mem[1], host_mem[2], host_mem[3], last_stop + 152 - first_start);
      $display("LATENCY store->peripheral strobe: uart=%0d pwm=%0d timer=%0d", lat_uart, lat_pwm, lat_tim);
      $display("pushes=%0d drops=%0d", n_push, n_drop);
    end
    // 2: receive -> peripheral RAM -> poll -> load -> echo
    2: begin
      n = 0;
      P(LUI(5, 20'h40000)); P(LW(6, 5, 12'h060)); P(BR(0, 6, 0, -13'd4)); P(LW(7, 5, 12'h040));
      P(LW(8, 5, 12'h060)); P(SW(7, 5, 0)); P(SELF);
      boot; repeat (50) @(negedge clk);
      fork
        host_tx_word(32'h534D4143);
        begin @(posedge dut.bridge1.uart_valid); t0 = cyc; while (R(7) === 0) @(negedge clk); $display("RX valid->x7 loaded cycles=%0d", cyc - t0); end
      join
      while (host_n < 4) @(negedge clk);
      check(R(7), 32'h534D4143, "x7"); check(R(6), 1, "status seen"); check(R(8), 0, "status cleared by read");
      check({host_mem[0], host_mem[1], host_mem[2], host_mem[3]}, 32'h534D4143, "echo");
      $display("ECHO %c%c%c%c", host_mem[0], host_mem[1], host_mem[2], host_mem[3]);
    end
    // 3: nine words with no reads: slot order, status flags, wrap-around
    3: begin
      n = 0; P(SELF); boot;
      for (i = 0; i < 8; i = i + 1) host_tx_word(32'hA0B0C000 + i);
      repeat (700) @(negedge clk);
      for (i = 0; i < 8; i = i + 1) check(dut.bridge1.ram.ram[i], 32'hA0B0C000 + i, "slot");
      check(dut.bridge1.ram.ram[8], 32'hFF, "status full");
      host_tx_word(32'hA0B0C008); repeat (700) @(negedge clk);
      $display("9th unread word: slot0=%08h status=%08h (slot 0 overwritten, no overrun flag)", dut.bridge1.ram.ram[0], dut.bridge1.ram.ram[8]);
    end
    // 4: back-to-back stores: where is the first lost store?
    4: for (k = 0; k < 2; k = k + 1) begin
      n = 0; P(LUI(5, 20'h40000)); P(LUI(6, 20'h000A0)); P(OPI(0, 6, 6, 3));
      for (i = 0; i < 26; i = i + 1) P(SW(6, 5, k ? 12'h000 : 12'h008));
      P(SELF);
      boot; clear_mon; repeat (200) @(negedge clk);
      $display("BURST26 target=%0s accepted=%0d lost=%0d first_lost_store=%0d", k ? "UART" : "PWM", n_push, n_drop, first_drop);
    end
    // 5: sustained store loops with a fixed spacing
    5: for (spacing = 2; spacing <= 5; spacing = spacing + 1) begin
      n = 0; P(LUI(5, 20'h40000)); P(LUI(6, 20'h000A0)); P(OPI(0, 6, 6, 3));
      P(SW(6, 5, 12'h008)); for (i = 0; i < spacing - 2; i = i + 1) P(NOP);
      w = -(spacing - 1) * 4; P(BR(0, 0, 0, w[12:0]));
      boot; clear_mon; repeat (3000) @(negedge clk);
      $display("LOOP spacing=%0d stores=%0d lost=%0d completed=%0d", spacing, n_push + n_drop, n_drop, n_done);
    end
    // 6: randomised differential test of the implemented instructions
    6: begin
      for (k = 0; k < 200; k = k + 1) begin
        u1 = $random(seed); l1 = $random(seed); u2 = $random(seed); l2 = $random(seed); im = $random(seed); sh = $random(seed);
        if (k % 10 == 0) begin u2 = u1; l2 = l1; end
        a = {u1, 12'b0} + {{20{l1[11]}}, l1}; b = {u2, 12'b0} + {{20{l2[11]}}, l2}; w = {{20{im[11]}}, im};
        n = 0;
        P(LUI(1, u1)); P(OPI(0, 1, 1, l1)); P(LUI(2, u2)); P(OPI(0, 2, 2, l2));
        P(OPR(0, 0, 3, 1, 2)); P(OPR(7'h20, 0, 4, 1, 2)); P(OPR(0, 1, 5, 1, 2)); P(OPR(0, 2, 6, 1, 2)); P(OPR(0, 3, 7, 1, 2));
        P(OPR(0, 4, 8, 1, 2)); P(OPR(0, 5, 9, 1, 2)); P(OPR(7'h20, 5, 10, 1, 2)); P(OPR(0, 6, 11, 1, 2)); P(OPR(0, 7, 12, 1, 2));
        P(OPI(0, 13, 1, im)); P(OPI(2, 14, 1, im)); P(OPI(3, 15, 1, im)); P(OPI(4, 16, 1, im)); P(OPI(6, 17, 1, im)); P(OPI(7, 18, 1, im));
        P(OPI(1, 19, 1, {7'h00, sh})); P(OPI(5, 20, 1, {7'h00, sh})); P(OPI(5, 21, 1, {7'h20, sh}));
        P(SW(1, 0, 12'd4)); P(LW(22, 0, 12'd4));
        P(OPI(0, 23, 0, 0)); P(BR(0, 1, 2, 13'd8)); P(OPI(0, 23, 0, 1));
        P(JAL(24, 21'd8)); P(NOP); P(JALR(25, 24, 12'd8)); P(NOP);
        boot; repeat (40) @(negedge clk);
        check(R(1), a, "lui/addi"); check(R(2), b, "lui/addi");
        check(R(3), a + b, "add"); check(R(4), a - b, "sub"); check(R(5), a << b[4:0], "sll");
        check(R(6), $signed(a) < $signed(b), "slt"); check(R(7), a < b, "sltu"); check(R(8), a ^ b, "xor");
        check(R(9), a >> b[4:0], "srl"); w = $signed(a) >>> b[4:0]; check(R(10), w, "sra");
        check(R(11), a | b, "or"); check(R(12), a & b, "and");
        w = {{20{im[11]}}, im};
        check(R(13), a + w, "addi"); check(R(14), $signed(a) < $signed(w), "slti"); check(R(15), a < w, "sltiu");
        check(R(16), a ^ w, "xori"); check(R(17), a | w, "ori"); check(R(18), a & w, "andi");
        check(R(19), a << sh, "slli"); check(R(20), a >> sh, "srli"); w = $signed(a) >>> sh; check(R(21), w, "srai");
        check(R(22), a, "sw/lw"); check(R(23), (a == b) ? 0 : 1, "beq");
        check(R(24), 32'd116, "jal link"); check(R(25), 32'd124, "jalr link");
      end
      // instructions outside the implemented subset: bne with equal operands must fall through
      n = 0; P(OPI(0, 1, 0, 5)); P(OPI(0, 2, 0, 5)); P(BR(1, 1, 2, 13'd8)); P(OPI(0, 3, 0, 1)); P(SELF);
      boot; repeat (20) @(negedge clk);
      $display("BNE (equal operands) x3=%0d, RV32I requires 1", R(3));
    end
    // 7: UART receiver tolerance to host bit-period error
    7: for (bitt = 284; bitt <= 326; bitt = bitt + 1) begin
      n = 0; P(SELF); boot; repeat (400) @(negedge clk);
      ok = 0;
      for (i = 0; i < 6; i = i + 1) begin
        w = (i == 0) ? 32'h00000000 : (i == 1) ? 32'hFFFFFFFF : (i == 2) ? 32'h55AA55AA : $random(seed);
        host_tx_word(w); repeat (900) @(negedge clk);
        if (dut.bridge1.ram.ram[i] === w) ok = ok + 1;
      end
      $display("RXTOL bit=%0d words_ok=%0d/6", bitt, ok);
    end
    endcase
    $display("TEST %0d checks=%0d fails=%0d", test, checks, fails);
    $finish;
  end
  initial begin #400_000_000; $display("TIMEOUT"); $finish; end
endmodule
