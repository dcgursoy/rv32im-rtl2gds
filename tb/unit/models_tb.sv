// Self-checking test of spi_flash_model and spi_psram_model.
//
// A bit-banged master, written from the data sheets, runs every modelled command in
// every mode, compares the contents, and seeds one protocol violation per check to
// show that the check fires. A seeded violation must raise exactly its own error
// class in exactly the addressed part. All other traffic must raise none.
//
// Signals have two values in Verilator: the few steps that need X or Z are skipped there
// and counted as skipped.

`default_nettype none

// Delays come from variables here, none of them is zero. The rest as in the models.
/* verilator lint_off ZERODLY */
/* verilator lint_off PROCASSINIT */
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off SYNCASYNCNET */

module models_tb;
  timeunit 1ns;
  timeprecision 1ps;

  // Error classes of the models (same numbers in both up to 11).
  localparam int E_CLOCK = 0, E_SETUP = 1, E_HOLD = 2, E_CSSETUP = 3, E_CSHOLD = 4, E_CSHIGH = 5,
                 E_EARLY = 6, E_CUT = 7, E_CMD = 8, E_STATE = 9, E_BUS = 10, E_XZ = 11,
                 E_MODE = 12, E_PINS = 13, E_CEM = 12, E_PAGE = 13, E_LONG = 14;

`ifdef VERILATOR
  localparam bit HAVE_X = 1'b0;
`else
  localparam bit HAVE_X = 1'b1;
`endif

  // Devices on one bus, each with its own chip select.
  localparam int IQ = 0, IM = 1, RAM = 2, RAME = 3, IQE = 4, ND = 5;
  localparam int unsigned SZ = 64 * 1024;

  logic [ND-1:0] cs = '1;
  logic          sck = 1'b0;
  logic          early = 1'b1;       // the clock reaches only the early device chosen below
  logic          to_ram = 1'b0;      // early clock: 0 to IQE, 1 to RAME
  logic [3:0]    mo = 4'h0, moe = 4'h0;
  wire  [3:0]    sd;
  assign sd[0] = moe[0] ? mo[0] : 1'bz;
  assign sd[1] = moe[1] ? mo[1] : 1'bz;
  assign sd[2] = moe[2] ? mo[2] : 1'bz;
  assign sd[3] = moe[3] ? mo[3] : 1'bz;
  wire sck_m = sck & ~early;
  // The early devices share the common clock after the early phase.
  wire sck_iqe  = sck & (~early | ~to_ram);
  wire sck_rame = sck & (~early | to_ram);

  spi_flash_model #(.BYTES(SZ)) u_iq (.cs_n(cs[IQ]), .sck(sck_m), .sd(sd));
  // Starts in QPI mode to test the parameter, then set_state() gives it a power-up and
  // later all other states a previous user may have left it in.
  spi_flash_model #(.BYTES(SZ), .QE_FIXED(1'b0), .QE_INIT(1'b0), .START_STATE(2), .START_WRAP(1'b1))
    u_im (.cs_n(cs[IM]), .sck(sck_m), .sd(sd));
  spi_psram_model #(.BYTES(SZ), .START_STATE(2), .START_WRAP32(1'b1)) u_ram (.cs_n(cs[RAM]), .sck(sck_m), .sd(sd));
  // Two devices for the power-up checks. Later they serve for the full address range
  // with a small store, and for page crossings with a relaxed tCEM.
  spi_psram_model #(.MEM_BYTES(4096), .POOL_PAGES(8), .T_CEM(1.0e6)) u_rame (.cs_n(cs[RAME]), .sck(sck_rame), .sd(sd));
  // The IQ data sheet names "continuous read mode" bits but describes no such mode. This
  // instance assumes that the silicon has it all the same.
  spi_flash_model #(.MEM_BYTES(4096), .POOL_PAGES(8), .HAS_CRM(1'b1)) u_iqe (.cs_n(cs[IQE]), .sck(sck_iqe), .sd(sd));

  // Error count of one device in one class.
  function int err_of(input int d, input int c);
    case (d)
      IQ:      err_of = u_iq.err_by[c];
      IM:      err_of = u_im.err_by[c];
      RAM:     err_of = u_ram.err_by[c];
      RAME:    err_of = u_rame.err_by[c];
      default: err_of = u_iqe.err_by[c];
    endcase
  endfunction

  function int all_errors();
    all_errors = u_iq.errors + u_im.errors + u_ram.errors + u_rame.errors + u_iqe.errors;
  endfunction

  // ----------------------------------------------------------------- requests
  localparam int SQ_FLASH_SPI = 0, SQ_FLASH_QPI = 1, SQ_RAM_SPI = 2, SQ_RAM_QPI = 3, SQ_RESET = 4;
  int    sq_req = 0, sq_ack = 0, sq_op = 0, sq_d = 0, sq_w = 1;
  real   sq_t = 0.0;
  bit    sq_qe = 1'b0;
  string sq_who;
  // One process owns the waveform code and the bookkeeping, a second one the test
  // sequences that several tests share. The tasks the tests call only leave a request
  // and wait: Verilator copies the body of a task to every call, and the build would
  // take minutes otherwise.
  localparam int OP_START = 0, OP_STOP = 1, OP_TICK = 2, OP_SEND = 3, OP_RECV = 4, OP_DUM = 5, OP_REG = 6,
                 OP_RD = 7, OP_WR = 8, OP_EXIT = 9, OP_CMP = 10, OP_CLEAN = 11, OP_SEED = 12, OP_WANT = 13;
  int          req = 0, ack = 0, op = 0;
  int          q_cls, q_d, q_cw, q_aw, q_mw, q_dum, q_dw, q_n, q_nw, q_sec;
  int unsigned q_sz;
  logic [7:0]  q_c, q_m, q_b1, q_b2, q_rx;
  logic [23:0] q_a;
  logic [3:0]  q_o, q_oe;
  string       q_name;

  // -------------------------------------------------------------- bookkeeping
  int checks = 0, fails = 0, skipped = 0, seeded = 0;
  int base_all = 0, base_dev = 0;

  task ok(input bit good, input string name);
    checks = checks + 1;
    if (!good) begin
      fails = fails + 1;
      $display("FAIL %0.3f ns: %s", $realtime, name);
    end
  endtask

  task eq8(input logic [7:0] got, input logic [7:0] exp, input string name);
    checks = checks + 1;
    if (got !== exp) begin
      fails = fails + 1;
      $display("FAIL %0.3f ns: %s: got %02x, expected %02x", $realtime, name, got, exp);
    end
  endtask

  // No error may have been reported since the last call of clean() or want().
  task m_clean;
    checks = checks + 1;
    if (all_errors() != base_all) begin
      fails = fails + 1;
      $display("FAIL %0.3f ns: %s: %0d unexpected model errors", $realtime, q_name, all_errors() - base_all);
    end
    base_all = all_errors();
  endtask

  task m_seed;
    base_dev = err_of(q_d, q_cls);
    $display("-- seeding: %s", q_name);
  endtask

  // The seeded violation raised its class, once or more, and nothing else.
  task m_want;
    int dd, da;
    dd = err_of(q_d, q_cls) - base_dev;
    da = all_errors() - base_all;
    checks = checks + 1;
    seeded = seeded + 1;
    if (dd != q_n || da != q_n) begin
      fails = fails + 1;
      $display("FAIL %0.3f ns: %s: class %0d raised %0d times (expected %0d), %0d errors in total",
               $realtime, q_name, q_cls, dd, q_n, da);
    end
    base_all = all_errors();
  endtask

  // ------------------------------------------------------------------- master
  real hp    = 10.0;        // half period of SCK
  real t_css = 10.0;        // chip select low to the first data
  real t_csh = 5.0;         // last falling edge to chip select high
  real t_cph = 60.0;        // chip select high time
  bit  late  = 1'b0;        // sample at the falling instead of the rising edge
  bit  park  = 1'b0;        // 1: the lines in keep stay driven high between frames
  int  dev   = 0;
  logic [3:0] rx;           // the four lines at the last sampling point
  logic [7:0] rb [0:127];   // bytes received
  logic [3:0] keep = 4'b1100;   // lines held high while not used (/HOLD and /WP)
  logic [7:0] xorv = 8'h00;     // varies the pattern between tests

  function logic [7:0] pat(input logic [23:0] a);
    pat = (a[7:0] * 8'd7) ^ (a[15:8] * 8'd29) ^ (a[23:16] * 8'd53) ^ 8'h5a;
  endfunction

  task go(input int o);
    op  = o;
    req = req + 1;
    wait (ack == req);
  endtask

  task m_start;
    dev   = q_d;
    mo    = 4'hf;
    moe   = keep;
    cs[dev] = 1'b0;
    #(t_css);
  endtask

  task m_stop;
    #(t_csh);
    cs[dev] = 1'b1;
    if (park) begin mo = 4'hf;  moe = keep; end
    else      moe = 4'h0;
    #(t_cph);
  endtask

  task m_tick(input logic [3:0] o, input logic [3:0] oe);
    mo = o;  moe = oe;
    #(hp);
    if (!late) rx = sd;
    sck = 1'b1;
    #(hp);
    if (late) rx = sd;
    sck = 1'b0;
  endtask

  // Frame parts. A list of bytes with their widths, then dummy clocks, then n bytes
  // read. A width of 0 leaves the byte out.
  logic [7:0] tx_b [0:7];
  int         tx_w [0:7];
  int         tx_n = 0;

  task put(input logic [7:0] b, input int w);
    if (w != 0) begin tx_b[tx_n] = b;  tx_w[tx_n] = w;  tx_n = tx_n + 1; end
  endtask

  task m_shift(input int pattern_bytes);
    logic [7:0] s;
    int w;
    for (int k = 0; k < tx_n + pattern_bytes; k = k + 1) begin
      if (k < tx_n) begin s = tx_b[k];  w = tx_w[k]; end
      else          begin s = pat(q_a + 24'(k - tx_n)) ^ xorv;  w = q_dw; end
      for (int i = 0; i < 8; i = i + w) begin
        if (w == 1)      m_tick({3'b110, s[7]},   4'b0001 | keep);
        else if (w == 2) m_tick({2'b11, s[7:6]},  4'b0011 | keep);
        else             m_tick(s[7:4],           4'b1111);
        s = s << w;
      end
    end
    tx_n = 0;
  endtask

  task m_read;
    logic [7:0] b;
    for (int i = 0; i < q_dum; i = i + 1) m_tick(4'hf, (q_dw == 4) ? 4'h0 : keep);
    for (int k = 0; k < q_n; k = k + 1) begin
      b = 8'h00;
      for (int i = 0; i < 8; i = i + q_dw) begin
        m_tick(4'hf, (q_dw == 4) ? 4'h0 : keep);
        if (q_dw == 1)      b = {b[6:0], rx[1]};
        else if (q_dw == 2) b = {b[5:0], rx[1:0]};
        else                b = {b[3:0], rx};
      end
      q_rx = b;
      if (op != OP_RECV) rb[k] = b;
    end
  endtask

  // n clocks with ones on the lines oe, /CS rises while the last clock is still high.
  task m_exit;
    for (int i = 0; i < q_n; i = i + 1) begin
      mo = 4'hf;  moe = q_oe | keep;
      #(hp);
      sck = 1'b1;
      #(hp);
      if (i == q_n - 1) begin cs[dev] = 1'b1;  #5;  moe = 4'h0; end
      sck = 1'b0;
    end
    #(t_cph);
  endtask

  task m_cmp;
    int unsigned x;
    int bad;
    bad = 0;
    for (int i = 0; i < q_n; i = i + 1) begin
      if (q_sec == 0) x = (32'(q_a) + i) & (q_sz - 1);
      else            x = (32'(q_a) & ~(q_sec - 1)) + ((32'(q_a) + i) & (q_sec - 1));
      if (rb[i] !== (pat(x[23:0]) ^ xorv)) begin
        if (bad == 0) $display("     first difference at byte %0d: got %02x, expected %02x", i, rb[i], pat(x[23:0]) ^ xorv);
        bad = bad + 1;
      end
    end
    ok(bad == 0, q_name);
  endtask

  initial
    forever begin
      wait (req != ack);
      if (op == OP_START || op == OP_REG || op == OP_RD || op == OP_WR || op == OP_EXIT) m_start();
      case (op)
        OP_TICK: m_tick(q_o, q_oe);
        OP_SEND: put(q_c, q_cw);
        OP_REG:  begin
          put(q_c, q_cw);
          if (q_nw > 0) put(q_b1, q_cw);
          if (q_nw > 1) put(q_b2, q_cw);
        end
        OP_RD, OP_WR: begin
          put(q_c, q_cw);
          put(q_a[23:16], q_aw);  put(q_a[15:8], q_aw);  put(q_a[7:0], q_aw);
          put(q_m, q_mw);
        end
        OP_EXIT: m_exit();
        OP_CMP:  m_cmp();
        OP_CLEAN: m_clean();
        OP_SEED: begin m_clean(); m_seed(); end
        OP_WANT: m_want();
        default: ;
      endcase
      m_shift((op == OP_WR) ? q_n : 0);
      if (op == OP_RECV || op == OP_DUM || op == OP_REG || op == OP_RD) m_read();
      if (op == OP_STOP || op == OP_REG || op == OP_RD || op == OP_WR) m_stop();
      ack = req;
    end

  // The calls the tests use.
  task start(input int d);
    q_d = d;  go(OP_START);
  endtask

  task stop();
    go(OP_STOP);
  endtask

  task tick(input logic [3:0] o, input logic [3:0] oe);
    q_o = o;  q_oe = oe;  go(OP_TICK);
  endtask

  task send(input logic [7:0] b, input int w);
    q_c = b;  q_cw = w;  go(OP_SEND);
  endtask

  task recv(output logic [7:0] b, input int w);
    q_dum = 0;  q_n = 1;  q_dw = w;  go(OP_RECV);  b = q_rx;
  endtask

  task dummies(input int n, input int dw);
    q_dum = n;  q_n = 0;  q_dw = dw;  go(OP_DUM);
  endtask

  // Command c on w lines, nw bytes written (d1 first), n bytes read.
  task regcmd(input int d, input logic [7:0] c, input int w, input logic [7:0] d1, input logic [7:0] d2,
              input int nw, input int n);
    q_d = d;  q_c = c;  q_cw = w;  q_dw = w;  q_b1 = d1;  q_b2 = d2;  q_nw = nw;  q_n = n;  q_dum = 0;
    go(OP_REG);
  endtask

  task cmd(input int d, input logic [7:0] c, input int w);
    regcmd(d, c, w, 8'h00, 8'h00, 0, 0);
  endtask

  task rdreg(input int d, input logic [7:0] c, input int w, input int n);
    regcmd(d, c, w, 8'h00, 8'h00, 0, n);
  endtask

  task wrreg(input int d, input logic [7:0] c, input int w, input logic [7:0] d1, input logic [7:0] d2, input int n);
    regcmd(d, c, w, d1, d2, n, 0);
  endtask

  task exit_frame(input int d, input int n, input logic [3:0] oe);
    q_d = d;  q_n = n;  q_oe = oe;  go(OP_EXIT);
  endtask

  task clean(input string name);
    q_name = name;  go(OP_CLEAN);
  endtask

  task seed(input int d, input int c, input string name);
    q_d = d;  q_cls = c;  q_name = name;  go(OP_SEED);
  endtask

  task want(input int d, input int c, input int n, input string name);
    q_d = d;  q_cls = c;  q_n = n;  q_name = name;  go(OP_WANT);
  endtask

  // Array read. cw = 0: no command byte (continuous read). mw = 0: no mode byte.
  task rd(input int d, input logic [7:0] c, input int cw, input logic [23:0] a, input int aw,
          input logic [7:0] m, input int mw, input int dum, input int dw, input int n);
    q_d = d;  q_c = c;  q_cw = cw;  q_a = a;  q_aw = aw;  q_m = m;  q_mw = mw;  q_dum = dum;  q_dw = dw;  q_n = n;
    go(OP_RD);
  endtask

  // Array write of n bytes of the pattern.
  task wr(input int d, input logic [7:0] c, input int cw, input logic [23:0] a, input int aw, input int dw, input int n);
    q_d = d;  q_c = c;  q_cw = cw;  q_a = a;  q_aw = aw;  q_mw = 0;  q_dw = dw;  q_n = n;
    go(OP_WR);
  endtask

  // Compares n received bytes with the pattern. sec = 0: rising addresses in a part
  // of size sz, else wrapped inside a section of sec bytes.
  task cmp(input logic [23:0] a, input int n, input int unsigned sz, input int sec, input string name);
    q_a = a;  q_n = n;  q_sz = sz;  q_sec = sec;  q_name = name;
    go(OP_CMP);
  endtask

  task fill_flash(input int unsigned a, input int n);
    for (int i = 0; i < n; i = i + 1) begin
      u_iq.poke(a + i, pat(24'((a + i) & (SZ - 1))));
      u_im.poke(a + i, pat(24'((a + i) & (SZ - 1))));
    end
  endtask

  // ------------------------------------------------------------- flash tests
  // The read commands of SPI mode. qe = 0 leaves out the quad commands.
  task s_flash_spi;
    rd(sq_d, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " 03h"});
    rd(sq_d, 8'h0b, 1, 24'h001234, 1, 8'h00, 0, 8, 1, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " 0Bh"});
    rd(sq_d, 8'h3b, 1, 24'h001234, 1, 8'h00, 0, 8, 2, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " 3Bh"});
    rd(sq_d, 8'hbb, 1, 24'h001234, 2, 8'hff, 2, 0, 2, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " BBh"});
    if (sq_qe) begin
      rd(sq_d, 8'h6b, 1, 24'h001234, 1, 8'h00, 0, 8, 4, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " 6Bh"});
      rd(sq_d, 8'heb, 1, 24'h001234, 4, 8'hff, 4, 4, 4, 6);  cmp(24'h001234, 6, SZ, 0, {sq_who, " EBh"});
      rd(sq_d, 8'heb, 1, 24'h001238, 4, 8'hf0, 4, 4, 4, 1);  cmp(24'h001238, 1, SZ, 0, {sq_who, " EBh one byte, M3-0 = 0"});
      rd(sq_d, 8'heb, 1, 24'h00fffc, 4, 8'hff, 4, 4, 4, 8);  cmp(24'h00fffc, 8, SZ, 0, {sq_who, " EBh over the end of the array"});
    end
    rd(sq_d, 8'h03, 1, 24'h00fffe, 1, 8'h00, 0, 0, 1, 4);  cmp(24'h00fffe, 4, SZ, 0, {sq_who, " 03h over the end of the array"});
    clean({sq_who, " SPI reads"});
  endtask

  task s_flash_qpi;
    logic [7:0] p;
    for (int k = 0; k < 4; k = k + 1) begin
      p = {2'b00, k[1:0], 2'b00, k[1:0]};
      wrreg(sq_d, 8'hc0, 4, p, 8'h00, 1);
      rd(sq_d, 8'h0b, 4, 24'h001234, 4, 8'h00, 0, 2 + 2 * k, 4, 6);
      cmp(24'h001234, 6, SZ, 0, {sq_who, $sformatf(" QPI 0Bh, %0d dummy clocks", 2 + 2 * k)});
      rd(sq_d, 8'heb, 4, 24'h001234, 4, 8'hff, 4, 2 * k, 4, 6);
      cmp(24'h001234, 6, SZ, 0, {sq_who, $sformatf(" QPI EBh, %0d dummy clocks with M7-0", 2 + 2 * k)});
      rd(sq_d, 8'h0c, 4, 24'h001234, 4, 8'h00, 0, 2 + 2 * k, 4, (8 << k) + 4);
      cmp(24'h001234, (8 << k) + 4, SZ, 8 << k, {sq_who, $sformatf(" QPI 0Ch, wrap %0d", 8 << k)});
    end
    rdreg(sq_d, 8'h9f, 4, 3);
    eq8(rb[0], 8'hef, {sq_who, " QPI 9Fh byte 0"});  eq8(rb[1], 8'h70, {sq_who, " QPI 9Fh byte 1"});
    eq8(rb[2], 8'h18, {sq_who, " QPI 9Fh byte 2"});
    rdreg(sq_d, 8'h05, 4, 2);  eq8(rb[0], 8'h00, {sq_who, " QPI 05h"});  eq8(rb[1], 8'h00, {sq_who, " QPI 05h repeated"});
    rdreg(sq_d, 8'h35, 4, 1);  eq8(rb[0], 8'h02, {sq_who, " QPI 35h"});
    rdreg(sq_d, 8'h15, 4, 1);  eq8(rb[0], 8'h60, {sq_who, " QPI 15h"});
    clean({sq_who, " QPI reads"});
  endtask

  // Reset by 66h and 99h on w lines, then the time the part needs.
  task s_reset;
    cmd(sq_d, 8'h66, sq_w);
    cmd(sq_d, 8'h99, sq_w);
    #(sq_t);
  endtask

  task s_ram_spi;
    xorv = 8'h11;  hp = 6.0;
    wr(sq_d, 8'h02, 1, 24'h000120, 1, 1, 6);
    hp = 16.0;  rd(sq_d, 8'h03, 1, 24'h000120, 1, 8'h00, 0, 0, 1, 6);  cmp(24'h000120, 6, SZ, 0, {sq_who, " 02h, 03h"});
    hp = 6.0;   rd(sq_d, 8'h0b, 1, 24'h000120, 1, 8'h00, 0, 8, 1, 6);  cmp(24'h000120, 6, SZ, 0, {sq_who, " 02h, 0Bh"});
    rd(sq_d, 8'heb, 1, 24'h000120, 4, 8'h00, 0, 6, 4, 6);              cmp(24'h000120, 6, SZ, 0, {sq_who, " 02h, EBh"});
    xorv = 8'h22;
    wr(sq_d, 8'h38, 1, 24'h000121, 4, 4, 5);
    rd(sq_d, 8'heb, 1, 24'h000121, 4, 8'h00, 0, 6, 4, 5);              cmp(24'h000121, 5, SZ, 0, {sq_who, " 38h, EBh"});
    rd(sq_d, 8'h0b, 1, 24'h000121, 1, 8'h00, 0, 8, 1, 5);              cmp(24'h000121, 5, SZ, 0, {sq_who, " 38h, 0Bh"});
    xorv = 8'h11;
    rd(sq_d, 8'heb, 1, 24'h000120, 4, 8'h00, 0, 6, 4, 1);              cmp(24'h000120, 1, SZ, 0, {sq_who, " neighbour byte kept"});
    hp = 10.0;
    clean({sq_who, " SPI commands"});
  endtask

  task s_ram_qpi;
    xorv = 8'h33;  hp = 6.0;
    wr(sq_d, 8'h02, 4, 24'h000220, 4, 4, 6);
    rd(sq_d, 8'heb, 4, 24'h000220, 4, 8'h00, 0, 6, 4, 6);              cmp(24'h000220, 6, SZ, 0, {sq_who, " QPI 02h, EBh"});
    hp = 7.6;
    rd(sq_d, 8'h0b, 4, 24'h000220, 4, 8'h00, 0, 4, 4, 6);              cmp(24'h000220, 6, SZ, 0, {sq_who, " QPI 02h, 0Bh"});
    xorv = 8'h44;  hp = 6.0;
    wr(sq_d, 8'h38, 4, 24'h000220, 4, 4, 3);
    rd(sq_d, 8'heb, 4, 24'h000220, 4, 8'h00, 0, 6, 4, 3);              cmp(24'h000220, 3, SZ, 0, {sq_who, " QPI 38h, EBh"});
    hp = 10.0;
    clean({sq_who, " QPI commands"});
  endtask

  initial
    forever begin
      wait (sq_req != sq_ack);
      case (sq_op)
        SQ_FLASH_SPI: s_flash_spi();
        SQ_FLASH_QPI: s_flash_qpi();
        SQ_RAM_SPI:   s_ram_spi();
        SQ_RAM_QPI:   s_ram_qpi();
        default:      s_reset();
      endcase
      sq_ack = sq_req;
    end

  task seq(input int o, input int d, input string who);
    sq_op = o;  sq_d = d;  sq_who = who;
    sq_req = sq_req + 1;
    wait (sq_ack == sq_req);
  endtask

  task flash_spi_reads(input int d, input bit qe, input string who);
    sq_qe = qe;  seq(SQ_FLASH_SPI, d, who);
  endtask

  task flash_qpi_reads(input int d, input string who);
    seq(SQ_FLASH_QPI, d, who);
  endtask

  task ram_spi(input int d, input string who);
    seq(SQ_RAM_SPI, d, who);
  endtask

  task ram_qpi(input int d, input string who);
    seq(SQ_RAM_QPI, d, who);
  endtask

  task soft_reset(input int d, input int w, input real t);
    sq_w = w;  sq_t = t;  seq(SQ_RESET, d, "");
  endtask

  task test_flash_iq;
    $display("== flash, IQ variant");
    flash_spi_reads(IQ, 1'b1, "IQ");
    rdreg(IQ, 8'h9f, 1, 3);
    eq8(rb[0], 8'hef, "IQ 9Fh byte 0");  eq8(rb[1], 8'h40, "IQ 9Fh byte 1");  eq8(rb[2], 8'h18, "IQ 9Fh byte 2");
    rdreg(IQ, 8'h05, 1, 2);  eq8(rb[0], 8'h00, "IQ 05h");  eq8(rb[1], 8'h00, "IQ 05h repeated");
    rdreg(IQ, 8'h35, 1, 2);  eq8(rb[0], 8'h02, "IQ 35h");  eq8(rb[1], 8'h02, "IQ 35h repeated");
    rdreg(IQ, 8'h15, 1, 1);  eq8(rb[0], 8'h60, "IQ 15h");
    cmd(IQ, 8'hff, 1);
    flash_spi_reads(IQ, 1'b1, "IQ after FFh");
    // Bytes nobody wrote read as erased.
    rd(IQ, 8'h03, 1, 24'h008000, 1, 8'h00, 0, 0, 1, 1);  eq8(rb[0], 8'hff, "IQ byte never written");
    // QE is fixed: a status write with QE = 0 goes through and does not change it.
    cmd(IQ, 8'h50, 1);
    wrreg(IQ, 8'h31, 1, 8'h00, 8'h00, 1);
    rdreg(IQ, 8'h35, 1, 1);  eq8(rb[0], 8'h02, "IQ QE stays 1");
    // Burst with wrap: only EBh follows it, and a reset ends it.
    for (int k = 0; k < 4; k = k + 1) begin
      start(IQ);  send(8'h77, 1);  dummies(6, 4);  send({1'b0, k[1:0], 1'b0, 4'h0}, 4);  stop();
      rd(IQ, 8'heb, 1, 24'h001234, 4, 8'hff, 4, 4, 4, (8 << k) + 4);
      cmp(24'h001234, (8 << k) + 4, SZ, 8 << k, $sformatf("IQ EBh, wrap %0d", 8 << k));
    end
    rd(IQ, 8'h6b, 1, 24'h001234, 1, 8'h00, 0, 8, 4, 68);  cmp(24'h001234, 68, SZ, 0, "IQ 6Bh ignores the wrap setting");
    soft_reset(IQ, 1, 30000.0);
    rd(IQ, 8'heb, 1, 24'h001234, 4, 8'hff, 4, 4, 4, 68);  cmp(24'h001234, 68, SZ, 0, "IQ EBh, wrap ended by the reset");
    clean("IQ registers and wrap");
    // SCK idle high (mode 3) is allowed by section 6.1.
    sck = 1'b1;  #20;
    dev = IQ;  mo = 4'hf;  moe = keep | 4'h1;  cs[IQ] = 1'b0;  #10;
    begin : mode3
      logic [31:0] s;
      s = {8'h03, 24'h001234};
      for (int i = 0; i < 32; i = i + 1) begin
        sck = 1'b0;  mo = {3'b110, s[31]};  s = s << 1;  #(hp);  sck = 1'b1;  #(hp);
      end
      for (int i = 0; i < 8; i = i + 1) begin
        sck = 1'b0;  moe = keep;  #(hp);  rb[0] = {rb[0][6:0], sd[1]};  sck = 1'b1;  #(hp);
      end
    end
    cs[IQ] = 1'b1;  moe = 4'h0;  #20;  sck = 1'b0;  #(t_cph);
    cmp(24'h001234, 1, SZ, 0, "IQ 03h in clock mode 3");
    clean("IQ clock mode 3");

    // Highest clock rates of the AC table, data taken at the falling edge.
    late = 1'b1;  hp = 3.76;
    rd(IQ, 8'h0b, 1, 24'h001234, 1, 8'h00, 0, 8, 1, 4);  cmp(24'h001234, 4, SZ, 0, "IQ 0Bh at 133 MHz");
    rd(IQ, 8'heb, 1, 24'h001234, 4, 8'hff, 4, 4, 4, 4);  cmp(24'h001234, 4, SZ, 0, "IQ EBh at 133 MHz");
    late = 1'b0;  hp = 10.0;
    clean("IQ at 133 MHz");
  endtask

  task test_flash_im;
    $display("== flash, IM variant");
    rdreg(IM, 8'h9f, 1, 3);
    eq8(rb[0], 8'hef, "IM 9Fh byte 0");  eq8(rb[1], 8'h70, "IM 9Fh byte 1");  eq8(rb[2], 8'h18, "IM 9Fh byte 2");
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h00, "IM 35h, QE = 0 from the factory");
    flash_spi_reads(IM, 1'b0, "IM, QE = 0");
    // Quad commands with QE = 0 are not accepted.
    seed(IM, E_STATE, "EBh while QE = 0");
    start(IM);  send(8'heb, 1);
    for (int i = 0; i < 24; i = i + 1) tick(4'hf, 4'b1100);
    ok(sd[1:0] === 2'bzz || !HAVE_X, "no output after EBh with QE = 0");
    stop();
    want(IM, E_STATE, 1, "EBh while QE = 0");
    seed(IM, E_STATE, "6Bh while QE = 0");
    rd(IM, 8'h6b, 1, 24'h001234, 1, 8'h00, 0, 8, 1, 2);
    want(IM, E_STATE, 1, "6Bh while QE = 0");
    seed(IM, E_STATE, "38h while QE = 0");
    cmd(IM, 8'h38, 1);
    want(IM, E_STATE, 1, "38h while QE = 0");
    flash_spi_reads(IM, 1'b0, "IM after the refused 38h");

    // /HOLD while QE = 0: the clock is ignored and DO floats.
    start(IM);  send(8'h03, 1);  send(8'h00, 1);  send(8'h12, 1);  send(8'h34, 1);  recv(rb[0], 1);
    for (int i = 0; i < 4; i = i + 1) begin tick(4'hf, 4'b1100); rb[1] = {rb[1][6:0], rx[1]}; end
    #6;  mo = 4'h7;  #14;
    if (HAVE_X) ok(sd[1] === 1'bz, "DO floats during /HOLD");
    for (int i = 0; i < 5; i = i + 1) tick(4'h7, 4'b1100);
    #6;  mo = 4'hf;  #10;
    for (int i = 0; i < 4; i = i + 1) begin tick(4'hf, 4'b1100); rb[1] = {rb[1][6:0], rx[1]}; end
    recv(rb[2], 1);
    stop();
    cmp(24'h001234, 3, SZ, 0, "IM 03h paused by /HOLD");
    ok(u_im.hold_events == 1, "one /HOLD condition counted");
    clean("IM /HOLD");
    seed(IM, E_PINS, "/HOLD falls 1 ns before CLK rises");
    start(IM);  send(8'h03, 1);
    mo = 4'hf;  #9;  mo = 4'h7;  #1;  sck = 1'b1;  #10;  sck = 1'b0;  #10;  mo = 4'hf;  #10;
    u_im.recovery = 1'b1;  stop();  u_im.recovery = 1'b0;      // the cut frame is not the subject
    want(IM, E_PINS, 1, "/HOLD falls 1 ns before CLK rises");
    seed(IM, E_PINS, "/HOLD rises 1 ns before CLK rises");
    start(IM);  send(8'h03, 1);  #6;  mo = 4'h7;  #20;  mo = 4'hf;  #1;  sck = 1'b1;  #10;  sck = 1'b0;  #10;
    u_im.recovery = 1'b1;  stop();  u_im.recovery = 1'b0;
    want(IM, E_PINS, 1, "/HOLD rises 1 ns before CLK rises");
    if (HAVE_X) begin
      seed(IM, E_XZ, "/HOLD floats while QE = 0");
      keep = 4'b0100;
      rdreg(IM, 8'h05, 1, 1);
      keep = 4'b1100;
      want(IM, E_XZ, 1, "/HOLD floats while QE = 0");
    end else skipped = skipped + 1;

    // QE set in the volatile register: gone after a reset.
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h02, "IM QE set, volatile");
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h00, "IM not busy after a volatile write");
    flash_spi_reads(IM, 1'b1, "IM, QE = 1");
    soft_reset(IM, 1, 30000.0);
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h00, "IM volatile QE lost by the reset");
    clean("IM volatile QE");

    // /WP: with SRP = 1 the status registers are locked while /WP is low.
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h01, 1, 8'h80, 8'h00, 1);
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h80, "IM SRP set, volatile");
    clean("IM SRP");
    seed(IM, E_STATE, "status write with SRP = 1 and /WP low");
    cmd(IM, 8'h50, 1);
    keep = 4'b1000;   // /WP is pulled low below by driving 0 through mo[2]
    start(IM);  mo = 4'b1000;  moe = 4'b1100;
    begin : wp_low
      logic [15:0] s;
      s = 16'h3102;
      for (int i = 0; i < 16; i = i + 1) begin tick({3'b100, s[15]}, 4'b1101); s = s << 1; end
    end
    stop();
    keep = 4'b1100;
    want(IM, E_STATE, 1, "status write with SRP = 1 and /WP low");
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h00, "IM status register kept its value");
    seed(IM, E_PINS, "/WP high only 10 ns before /CS falls");
    mo = 4'b1000;  moe = 4'b1100;  #40;  mo = 4'b1100;  #10;
    park = 1'b1;  wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);  park = 1'b0;
    #100;  moe = 4'h0;  #20;
    want(IM, E_PINS, 1, "/WP high only 10 ns before /CS falls");
    seed(IM, E_PINS, "/WP falls 60 ns after a status write");
    soft_reset(IM, 1, 30000.0);
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h01, 1, 8'h80, 8'h00, 1);
    cmd(IM, 8'h50, 1);
    mo = 4'b1100;  moe = 4'b1100;  #40;
    park = 1'b1;  wrreg(IM, 8'h11, 1, 8'h60, 8'h00, 1);  park = 1'b0;
    mo = 4'b1000;  moe = 4'b1100;  #40;  moe = 4'h0;  #200;
    want(IM, E_PINS, 1, "/WP falls 60 ns after a status write");
    soft_reset(IM, 1, 30000.0);

    // QE set for good.
    cmd(IM, 8'h06, 1);  rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h02, "IM WEL set");
    wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);
    rdreg(IM, 8'h05, 1, 2);  eq8(rb[0], 8'h03, "IM busy during tW");  eq8(rb[1], 8'h03, "IM still busy");
    seed(IM, E_STATE, "03h while busy");
    rd(IM, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 1);
    want(IM, E_STATE, 1, "03h while busy");
    #(15.0e6);
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h00, "IM ready after tW");
    soft_reset(IM, 1, 30000.0);
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h02, "IM non-volatile QE survives the reset");
    flash_spi_reads(IM, 1'b1, "IM, QE = 1 for good");
    seed(IM, E_STATE, "status write without write enable");
    wrreg(IM, 8'h31, 1, 8'h00, 8'h00, 1);
    want(IM, E_STATE, 1, "status write without write enable");

    // 01h with two bytes writes both registers, with a broken byte count none.
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h01, 1, 8'h1c, 8'h42, 2);
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h1c, "IM 01h with two bytes, register 1");
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h42, "IM 01h with two bytes, register 2");
    clean("IM 01h");
    seed(IM, E_CUT, "status write cut after five data bits");
    cmd(IM, 8'h50, 1);
    start(IM);  send(8'h01, 1);  for (int i = 0; i < 5; i = i + 1) tick(4'hc, 4'hd);  stop();
    want(IM, E_CUT, 1, "status write cut after five data bits");
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h1c, "IM cut status write had no effect");
    soft_reset(IM, 1, 30000.0);

    // Continuous read entered and left by the controller itself.
    rd(IM, 8'heb, 1, 24'h001234, 4, 8'ha5, 4, 4, 4, 3);  cmp(24'h001234, 3, SZ, 0, "IM EBh with M5-4 = 10");
    rd(IM, 8'h00, 0, 24'h001230, 4, 8'ha0, 4, 4, 4, 3);  cmp(24'h001230, 3, SZ, 0, "IM continuous read, first");
    rd(IM, 8'h00, 0, 24'h001234, 4, 8'hff, 4, 4, 4, 3);  cmp(24'h001234, 3, SZ, 0, "IM continuous read, last");
    flash_spi_reads(IM, 1'b1, "IM after continuous read");
    // QPI mode entered and left by the controller itself.
    cmd(IM, 8'h38, 1);
    flash_qpi_reads(IM, "IM");
    cmd(IM, 8'hff, 4);
    flash_spi_reads(IM, 1'b1, "IM after QPI");
    clean("IM modes");
    seed(IM, E_STATE, "C0h in SPI mode");
    wrreg(IM, 8'hc0, 1, 8'h00, 8'h00, 1);
    want(IM, E_STATE, 1, "C0h in SPI mode");
  endtask

  int wn;
  task left_in(input int n, input bit wrap, input string name);
    $display("== flash left in %s", name);
    u_im.set_state(n, wrap);
    #100;
  endtask

  // Parts left in some mode by a previous user, and what brings them back.
  task test_flash_left_over;
    $display("== flash left in another mode");
    left_in(2, 1'b0, "QPI mode");
    // QPI: SPI frames do not reach it, a QPI-framed reset does.
    // The part also samples IO1, which floats in an SPI frame. Verilator reads it as 0.
    seed(IM, HAVE_X ? E_XZ : E_CMD, "SPI-framed 66h to a part in QPI mode");
    cmd(IM, 8'h66, 1);
    want(IM, HAVE_X ? E_XZ : E_CMD, 1, "SPI-framed 66h to a part in QPI mode");
    wn = u_im.ignored_frames;
    u_im.recovery = 1'b1;
    cmd(IM, 8'h66, 1);  cmd(IM, 8'h99, 1);
    u_im.recovery = 1'b0;
    ok(u_im.ignored_frames == wn + 2, "with recovery = 1 both frames are counted instead");
    ok(u_im.qpi, "part is still in QPI mode");
    flash_qpi_reads(IM, "IM left in QPI");
    seed(IM, E_STATE, "03h in QPI mode");
    cmd(IM, 8'h03, 4);
    want(IM, E_STATE, 1, "03h in QPI mode");
    soft_reset(IM, 4, 30000.0);
    flash_spi_reads(IM, 1'b1, "IM left in QPI, after QPI reset");
    clean("left in QPI");

    left_in(3, 1'b1, "continuous read, SPI mode");
    // Continuous read in SPI mode. The part takes the eight clocks of 66h as address and
    // M7-M0. Bit 1 of 66h is M4 and it is 1, so the frame ends the mode but is no
    // reset enable: the 99h that follows has no effect, a second 66h, 99h resets.
    seed(IM, E_STATE, "66h, 99h to a part in continuous read");
    cmd(IM, 8'h66, 1);
    ok(u_im.crm == 2'd0, "the first 66h ends continuous read");
    cmd(IM, 8'h99, 1);
    want(IM, E_STATE, 1, "66h, 99h to a part in continuous read");
    ok(u_im.wrap_on, "no reset yet, the wrap setting is still there");
    soft_reset(IM, 1, 30000.0);
    ok(!u_im.wrap_on, "the second 66h, 99h is a reset");
    // FFh on IO0 for eight clocks, with the other lines floating as the sheet allows.
    rd(IM, 8'heb, 1, 24'h001234, 4, 8'ha5, 4, 4, 4, 3);
    ok(u_im.crm == 2'd1, "continuous read entered again");
    keep = 4'b0000;
    cmd(IM, 8'hff, 1);
    keep = 4'b1100;
    ok(u_im.crm == 2'd0, "FFh on IO0 alone ends continuous read");
    flash_spi_reads(IM, 1'b1, "IM after FFh on IO0");
    clean("left in continuous read");

    left_in(4, 1'b0, "continuous read, QPI mode");
    // Continuous read inside QPI mode: first M4 = 1, then FFh, both with all lines high.
    // With two dummy clocks the falling edge after clock eight launches data, against
    // the controller. Raising /CS while the clock is high avoids it.
    seed(IM, E_BUS, "eight clocks of Fh, then the falling edge with /CS low");
    start(IM);  for (int i = 0; i < 8; i = i + 1) tick(4'hf, 4'hf);  stop();
    want(IM, E_BUS, 1, "eight clocks of Fh, then the falling edge with /CS low");
    rd(IM, 8'heb, 4, 24'h001234, 4, 8'ha5, 4, 0, 4, 3);
    ok(u_im.crm == 2'd1, "continuous read in QPI mode entered again");
    exit_frame(IM, 8, 4'hf);
    ok(u_im.crm == 2'd0 && u_im.qpi, "eight clocks of Fh end continuous read, QPI stays");
    cmd(IM, 8'hff, 4);
    ok(!u_im.qpi, "FFh ends QPI mode");
    flash_spi_reads(IM, 1'b1, "IM left in continuous QPI read");
    clean("left in continuous QPI read");

    left_in(5, 1'b0, "power-down");
    // Power-down: not even the reset is recognised, only ABh.
    seed(IM, E_STATE, "reset in power-down");
    cmd(IM, 8'h66, 1);  cmd(IM, 8'h99, 1);
    want(IM, E_STATE, 2, "reset in power-down");
    cmd(IM, 8'hab, 1);
    #3000;
    flash_spi_reads(IM, 1'b0, "IM after ABh");
    cmd(IM, 8'hb9, 1);  #3000;
    start(IM);  send(8'hab, 1);  dummies(24, 1);  recv(rb[0], 1);  recv(rb[1], 1);  stop();
    eq8(rb[0], 8'h17, "ABh device ID");  eq8(rb[1], 8'h17, "ABh device ID repeated");
    clean("power-down");
    seed(IM, E_EARLY, "access right after the release from power-down");
    rdreg(IM, 8'h05, 1, 1);
    want(IM, E_EARLY, 1, "access right after the release from power-down");
    #3000;

    left_in(6, 1'b0, "continuous dual read");
    // Continuous dual read: 16 clocks are needed, eight end inside the address.
    seed(IM, E_CUT, "FFh for eight clocks in continuous dual read");
    cmd(IM, 8'hff, 1);
    want(IM, E_CUT, 1, "FFh for eight clocks in continuous dual read");
    ok(u_im.crm == 2'd2, "continuous dual read is still on");
    // Address FFFFFFh holds zeros here, so that the conflict shows in Verilator too.
    u_im.poke(32'h0000ffff, 8'h00);
    seed(IM, E_BUS, "FFFFh on IO0, then the falling edge with /CS low");
    start(IM);  send(8'hff, 1);  send(8'hff, 1);  stop();
    want(IM, E_BUS, 1, "FFFFh on IO0, then the falling edge with /CS low");
    rd(IM, 8'hbb, 1, 24'h001234, 2, 8'ha5, 2, 0, 2, 3);
    begin : same_in_recovery
      int w;
      w = u_im.warnings;
      u_im.recovery = 1'b1;
      start(IM);  send(8'hff, 1);  send(8'hff, 1);  stop();
      u_im.recovery = 1'b0;
      ok(u_im.warnings == w + 1, "with recovery = 1 the same conflict is a warning");
    end
    u_im.poke(32'h0000ffff, pat(24'h00ffff));
    rd(IM, 8'hbb, 1, 24'h001234, 2, 8'ha5, 2, 0, 2, 3);
    exit_frame(IM, 16, 4'h1);
    ok(u_im.crm == 2'd0, "sixteen clocks end continuous dual read");
    flash_spi_reads(IM, 1'b0, "IM after FFFFh");
    clean("left in continuous dual read");
  endtask

  // Two-clock frames sent to a part in SPI mode, question (a).
  task test_short_frames;
    int n_ign;
    $display("== QPI-framed commands to parts in SPI mode");
    seed(IQ, E_CUT, "QPI-framed 66h, 99h to the flash in SPI mode");
    cmd(IQ, 8'h66, 4);  cmd(IQ, 8'h99, 4);
    want(IQ, E_CUT, 2, "QPI-framed 66h, 99h to the flash in SPI mode");
    rd(IQ, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 2);  cmp(24'h001234, 2, SZ, 0, "flash unaffected, no tRST needed");
    seed(RAM, E_CUT, "QPI-framed 66h, 99h to the RAM in SPI mode");
    cmd(RAM, 8'h66, 4);  cmd(RAM, 8'h99, 4);
    want(RAM, E_CUT, 2, "QPI-framed 66h, 99h to the RAM in SPI mode");
    u_iq.recovery = 1'b1;  n_ign = u_iq.ignored_frames;
    cmd(IQ, 8'h66, 4);  cmd(IQ, 8'h99, 4);
    u_iq.recovery = 1'b0;
    ok(u_iq.ignored_frames == n_ign + 2, "with recovery = 1 the short frames are counted instead");
    clean("recovery = 1");
    // An incomplete frame between 66h and 99h.
    seed(IQ, E_STATE, "short frame between 66h and 99h");
    cmd(IQ, 8'h66, 1);
    u_iq.recovery = 1'b1;  cmd(IQ, 8'hff, 4);  u_iq.recovery = 1'b0;
    cmd(IQ, 8'h99, 1);
    want(IQ, E_STATE, 1, "short frame between 66h and 99h");
  endtask

  task test_flash_errors;
    $display("== flash, seeded violations");
    seed(IQ, E_CLOCK, "03h with a period of 19.9 ns");
    hp = 9.95;  rd(IQ, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 2);  hp = 10.0;
    want(IQ, E_CLOCK, 1, "03h with a period of 19.9 ns");
    seed(IQ, E_CLOCK, "0Bh with a period of 7.5 ns");
    late = 1'b1;  hp = 3.75;  rd(IQ, 8'h0b, 1, 24'h001234, 1, 8'h00, 0, 8, 1, 2);  hp = 10.0;  late = 1'b0;
    want(IQ, E_CLOCK, 1, "0Bh with a period of 7.5 ns");
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);
    seed(IM, E_CLOCK, "QPI 0Bh with two dummy clocks at 19 ns");
    cmd(IM, 8'h38, 1);  wrreg(IM, 8'hc0, 4, 8'h00, 8'h00, 1);
    hp = 9.5;  rd(IM, 8'h0b, 4, 24'h001234, 4, 8'h00, 0, 2, 4, 2);  hp = 10.0;
    cmd(IM, 8'hff, 4);
    want(IM, E_CLOCK, 1, "QPI 0Bh with two dummy clocks at 19 ns");
    seed(IQ, E_CLOCK, "high pulse of 3 ns");
    start(IQ);  send(8'h05, 1);
    mo = 4'hf;  moe = keep;  #17;  sck = 1'b1;  #3;  sck = 1'b0;
    for (int i = 0; i < 7; i = i + 1) tick(4'hf, keep);
    stop();
    want(IQ, E_CLOCK, 1, "high pulse of 3 ns");
    seed(IQ, E_SETUP, "data 0.5 ns before the clock");
    start(IQ);
    mo = 4'hf;  moe = 4'hd;  #9.5;  mo = 4'hc;  #0.5;  sck = 1'b1;  #10;  sck = 1'b0;
    for (int i = 0; i < 7; i = i + 1) tick({3'b110, i == 4 || i == 6}, 4'hd);     // 05h
    recv(rb[0], 1);
    stop();
    want(IQ, E_SETUP, 1, "data 0.5 ns before the clock");
    seed(IQ, E_HOLD, "data gone 1.5 ns after the clock");
    start(IQ);
    mo = 4'hc;  moe = 4'hd;  #10;  sck = 1'b1;  #1.5;  mo = 4'hd;  #8.5;  sck = 1'b0;
    for (int i = 0; i < 7; i = i + 1) tick({3'b110, i == 4 || i == 6}, 4'hd);
    recv(rb[0], 1);
    stop();
    want(IQ, E_HOLD, 1, "data gone 1.5 ns after the clock");
    seed(IQ, E_CSSETUP, "/CS low 2.5 ns before the clock");
    t_css = 0.0;
    start(IQ);  mo = 4'hc;  moe = 4'hd;  #2.5;  sck = 1'b1;  #10;  sck = 1'b0;
    for (int i = 0; i < 7; i = i + 1) tick({3'b110, i == 4 || i == 6}, 4'hd);
    recv(rb[0], 1);
    t_css = 10.0;
    stop();
    want(IQ, E_CSSETUP, 1, "/CS low 2.5 ns before the clock");
    seed(IQ, E_CSHOLD, "/CS high 2 ns after the clock");
    start(IQ);  send(8'h05, 1);
    for (int i = 0; i < 7; i = i + 1) tick(4'hf, keep);
    mo = 4'hf;  #10;  sck = 1'b1;  #2;  cs[IQ] = 1'b1;  #10;  sck = 1'b0;  moe = 4'h0;  #(t_cph);
    want(IQ, E_CSHOLD, 1, "/CS high 2 ns after the clock");
    seed(IQ, E_CSHOLD, "/CS low 2 ns after a clock edge");
    sck = 1'b1;  #2;
    start(IQ);  sck = 1'b0;  send(8'h05, 1);  recv(rb[0], 1);  stop();
    want(IQ, E_CSHOLD, 1, "/CS low 2 ns after a clock edge");
    seed(IQ, E_CSHOLD, "clock 2 ns after /CS high");
    t_cph = 2.0;  rdreg(IQ, 8'h05, 1, 1);  sck = 1'b1;  #20;  sck = 1'b0;  t_cph = 60.0;  #60;
    want(IQ, E_CSHOLD, 1, "clock 2 ns after /CS high");
    seed(IQ, E_CSHIGH, "/CS high for 9 ns after a read");
    t_cph = 9.0;  rdreg(IQ, 8'h05, 1, 1);  t_cph = 60.0;  rdreg(IQ, 8'h05, 1, 1);
    want(IQ, E_CSHIGH, 1, "/CS high for 9 ns after a read");
    seed(IQ, E_CSHIGH, "/CS high for 45 ns after a status write");
    cmd(IQ, 8'h50, 1);
    t_cph = 45.0;  wrreg(IQ, 8'h31, 1, 8'h02, 8'h00, 1);  t_cph = 60.0;
    rdreg(IQ, 8'h05, 1, 1);
    want(IQ, E_CSHIGH, 1, "/CS high for 45 ns after a status write");
    seed(IQ, E_EARLY, "access during tRST");
    soft_reset(IQ, 1, 29000.0);
    rdreg(IQ, 8'h05, 1, 1);
    #1000;
    want(IQ, E_EARLY, 1, "access during tRST");
    seed(IQ, E_CUT, "/CS high inside the instruction");
    start(IQ);  for (int i = 0; i < 5; i = i + 1) tick(4'hc, 4'hd);  stop();
    want(IQ, E_CUT, 1, "/CS high inside the instruction");
    seed(IQ, E_CUT, "/CS high inside the address");
    start(IQ);  send(8'h03, 1);  send(8'h00, 1);  stop();
    want(IQ, E_CUT, 1, "/CS high inside the address");
    seed(IQ, E_CMD, "command A3h");
    cmd(IQ, 8'ha3, 1);
    want(IQ, E_CMD, 1, "command A3h");
    seed(IQ, E_CMD, "38h to the IQ variant");
    cmd(IQ, 8'h38, 1);
    want(IQ, E_CMD, 1, "38h to the IQ variant");
    seed(IQ, E_CMD, "page program, not modelled");
    cmd(IQ, 8'h02, 1);
    want(IQ, E_CMD, 1, "page program, not modelled");
    seed(IQ, E_STATE, "99h alone");
    cmd(IQ, 8'h99, 1);
    want(IQ, E_STATE, 1, "99h alone");
    seed(IQ, E_STATE, "05h between 66h and 99h");
    cmd(IQ, 8'h66, 1);  rdreg(IQ, 8'h05, 1, 1);  cmd(IQ, 8'h99, 1);
    want(IQ, E_STATE, 1, "05h between 66h and 99h");
    seed(IQ, E_LONG, "66h with two extra clocks");
    start(IQ);  send(8'h66, 1);  tick(4'hc, 4'hd);  tick(4'hc, 4'hd);  stop();
    want(IQ, E_LONG, 1, "66h with two extra clocks");
    seed(IQ, E_MODE, "M7-M0 = A0h to the IQ variant");
    rd(IQ, 8'heb, 1, 24'h001234, 4, 8'ha0, 4, 4, 4, 2);
    want(IQ, E_MODE, 1, "M7-M0 = A0h to the IQ variant");
    rd(IQ, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 2);  cmp(24'h001234, 2, SZ, 0, "IQ has no continuous read");

    // Contention. First with levels that differ, then lines released too late.
    seed(IQ, E_BUS, "controller drives ones into the data of EBh");
    start(IQ);  send(8'heb, 1);  send(8'h00, 4);  send(8'h12, 4);  send(8'h34, 4);  send(8'hff, 4);  dummies(4, 4);
    for (int i = 0; i < 8; i = i + 1) tick(4'hf, 4'hf);
    stop();
    want(IQ, E_BUS, 1, "controller drives ones into the data of EBh");
    if (HAVE_X) begin
      seed(IQ, E_BUS, "controller releases the lines 0.5 ns too late, same level as the data");
      start(IQ);  send(8'heb, 1);  send(8'h00, 4);  send(8'h12, 4);  send(8'h34, 4);  send(8'hff, 4);  dummies(3, 4);
      rb[0] = pat(24'h001234);
      tick(rb[0][7:4], 4'hf);  #0.5;  moe = 4'h0;
      for (int i = 0; i < 2; i = i + 1) begin #(hp - ((i == 0) ? 0.5 : 0.0));  sck = 1'b1;  #(hp);  sck = 1'b0;  end
      stop();
      want(IQ, E_BUS, 1, "controller releases the lines 0.5 ns too late");
      seed(IQ, E_XZ, "address line floats");
      start(IQ);  send(8'h03, 1);  send(8'h00, 1);  for (int i = 0; i < 8; i = i + 1) tick(4'hc, 4'hc);
      send(8'h00, 1);  recv(rb[0], 1);  stop();
      ok((^rb[0]) === 1'bx, "data of an unknown address are unknown");
      want(IQ, E_XZ, 1, "address line floats");
    end else skipped = skipped + 2;

    // Output timing: old level until tCLQX, new level from tCLQV, high-Z after tSHQZ.
    // Alternating bits are needed: a poked byte AAh.
    u_iq.poke(32'h00000400, 8'haa);
    start(IQ);  send(8'h03, 1);  send(8'h00, 1);  send(8'h04, 1);  send(8'h00, 1);
    tick(4'hf, keep);                                        // bit 7 = 1 sampled, SCK just fell
    eq8({7'd0, rx[1]}, 8'h01, "tCLQV: bit 7");
    #1.4;  ok(sd[1] === 1'b1, "output holds for tCLQX");
    #2.6;  ok(HAVE_X ? (sd[1] === 1'bx) : (sd[1] === 1'b1), "output undefined between tCLQX and tCLQV");
    #2.1;  ok(sd[1] === 1'b0, "output valid after tCLQV");
    #3.9;  sck = 1'b1;  #10;  cs[IQ] = 1'b1;  moe = 4'h0;
    #0.1;  if (HAVE_X) ok(sd[1] === 1'bx, "output undefined once /CS is high");
    #7.0;  if (HAVE_X) ok(sd[1] === 1'bz, "output floats after tSHQZ");
    sck = 1'b0;  #60;
    clean("flash output timing");
  endtask

  // --------------------------------------------------------------- RAM tests
  task test_ram;
    $display("== RAM");
    seed(RAM, E_STATE, "read before the reset that follows power-up");
    rd(RAM, 8'h0b, 1, 24'h000000, 1, 8'h00, 0, 8, 1, 1);
    want(RAM, E_STATE, 1, "read before the reset that follows power-up");
    cmd(RAM, 8'h66, 1);  cmd(RAM, 8'h99, 1);
    hp = 16.0;
    rd(RAM, 8'h9f, 1, 24'h000000, 1, 8'h00, 0, 0, 1, 3);
    eq8(rb[0], 8'h0d, "RAM 9Fh manufacturer");  eq8(rb[1], 8'h5d, "RAM 9Fh known good die");
    ok(rb[2][7:5] === 3'b010, "RAM 9Fh density");
    clean("RAM initialisation");
    ram_spi(RAM, "RAM");
    seed(RAM, E_STATE, "9Fh after other commands");
    hp = 16.0;  rd(RAM, 8'h9f, 1, 24'h000000, 1, 8'h00, 0, 0, 1, 1);  hp = 10.0;
    want(RAM, E_STATE, 1, "9Fh after other commands");
    cmd(RAM, 8'h35, 1);
    ram_qpi(RAM, "RAM");
    seed(RAM, E_STATE, "03h in QPI mode");
    cmd(RAM, 8'h03, 4);
    want(RAM, E_STATE, 1, "03h in QPI mode");
    cmd(RAM, 8'hf5, 4);
    ram_spi(RAM, "RAM after F5h");
    seed(RAM, E_STATE, "F5h in SPI mode");
    cmd(RAM, 8'hf5, 1);
    want(RAM, E_STATE, 1, "F5h in SPI mode");

    // Linear burst over one page boundary and over the end of the array.
    xorv = 8'h55;  hp = 6.0;
    wr(RAM, 8'h38, 1, 24'h0003fc, 4, 4, 8);
    rd(RAM, 8'heb, 1, 24'h0003fc, 4, 8'h00, 0, 6, 4, 8);            cmp(24'h0003fc, 8, SZ, 0, "RAM burst over a page boundary");
    // Bursts wrapped at 32 bytes. The faster clock is allowed now.
    cmd(RAM, 8'hc0, 1);
    xorv = 8'h66;
    wr(RAM, 8'h38, 1, 24'h000420, 4, 4, 32);
    late = 1'b1;  hp = 4.6;
    rd(RAM, 8'heb, 1, 24'h00043c, 4, 8'h00, 0, 6, 4, 36);           cmp(24'h00043c, 36, SZ, 32, "RAM read wrapped at 32 bytes, 109 MHz");
    late = 1'b0;  hp = 6.0;
    clean("RAM wrap");
    // The write wraps too: 4 bytes from 43Eh end at 421h.
    start(RAM);  send(8'h38, 1);  send(8'h00, 4);  send(8'h04, 4);  send(8'h3e, 4);
    send(8'he0, 4);  send(8'he1, 4);  send(8'he2, 4);  send(8'he3, 4);  stop();
    rd(RAM, 8'heb, 1, 24'h000420, 4, 8'h00, 0, 6, 4, 2);
    eq8(rb[0], 8'he2, "RAM wrapped write, byte 2");  eq8(rb[1], 8'he3, "RAM wrapped write, byte 3");
    cmd(RAM, 8'hc0, 1);
    xorv = 8'h55;
    rd(RAM, 8'heb, 1, 24'h0003fc, 4, 8'h00, 0, 6, 4, 8);            cmp(24'h0003fc, 8, SZ, 0, "RAM linear again after the second C0h");
    // The contents survive a reset, the QPI mode does not.
    cmd(RAM, 8'h35, 1);
    soft_reset(RAM, 4, 0.0);
    rd(RAM, 8'heb, 1, 24'h0003fc, 4, 8'h00, 0, 6, 4, 8);            cmp(24'h0003fc, 8, SZ, 0, "RAM contents survive the reset");
    clean("RAM reset");
    hp = 10.0;

    // Left in QPI mode with wrapped bursts by a previous user.
    u_ram.set_state(2, 1'b1);
    seed(RAM, HAVE_X ? E_XZ : E_CMD, "SPI-framed 66h, 99h to a RAM in QPI mode");
    cmd(RAM, 8'h66, 1);  cmd(RAM, 8'h99, 1);
    want(RAM, HAVE_X ? E_XZ : E_CMD, 2, "SPI-framed 66h, 99h to a RAM in QPI mode");
    ok(u_ram.qpi, "RAM is still in QPI mode");
    xorv = 8'h77;  hp = 6.0;
    wr(RAM, 8'h02, 4, 24'h000020, 4, 4, 32);
    rd(RAM, 8'heb, 4, 24'h000038, 4, 8'h00, 0, 6, 4, 32);          cmp(24'h000038, 32, SZ, 32, "RAM left in QPI and wrap mode");
    soft_reset(RAM, 4, 0.0);
    rd(RAM, 8'heb, 1, 24'h000020, 4, 8'h00, 0, 6, 4, 32);          cmp(24'h000020, 32, SZ, 0, "RAM in SPI mode after the QPI reset");
    ok(!u_ram.wrap32, "RAM linear burst after the reset");
    ram_spi(RAM, "RAM left in QPI");
    hp = 10.0;
  endtask

  task test_ram_errors;
    int lost_before;
    $display("== RAM, seeded violations");
    seed(RAM, E_EARLY, "command 40 ns after the reset");
    t_cph = 20.0;  t_css = 10.0;
    cmd(RAM, 8'h66, 1);  cmd(RAM, 8'h99, 1);
    rd(RAM, 8'h0b, 1, 24'h000000, 1, 8'h00, 0, 8, 1, 1);
    t_cph = 60.0;
    want(RAM, E_EARLY, 1, "command 40 ns after the reset");
    seed(RAM, E_CLOCK, "03h with a period of 30 ns");
    hp = 15.0;  rd(RAM, 8'h03, 1, 24'h000120, 1, 8'h00, 0, 0, 1, 1);
    want(RAM, E_CLOCK, 1, "03h with a period of 30 ns");
    seed(RAM, E_CLOCK, "linear EBh with a period of 11 ns");
    late = 1'b1;  hp = 5.5;  rd(RAM, 8'heb, 1, 24'h000120, 4, 8'h00, 0, 6, 4, 2);  late = 1'b0;
    want(RAM, E_CLOCK, 1, "linear EBh with a period of 11 ns");
    seed(RAM, E_CLOCK, "QPI 0Bh with a period of 15 ns");
    hp = 10.0;  cmd(RAM, 8'h35, 1);
    hp = 7.5;  rd(RAM, 8'h0b, 4, 24'h000220, 4, 8'h00, 0, 4, 4, 2);
    hp = 10.0;  cmd(RAM, 8'hf5, 4);
    want(RAM, E_CLOCK, 1, "QPI 0Bh with a period of 15 ns");
    seed(RAM, E_CLOCK, "66h with a low pulse of 4 ns");
    start(RAM);  mo = 4'hc;  moe = 4'hd;  #10;  sck = 1'b1;  #10;  sck = 1'b0;  mo = 4'hd;  #4;  sck = 1'b1;  #16;  sck = 1'b0;
    for (int i = 2; i < 8; i = i + 1) tick({3'b110, i == 2 || i == 5 || i == 6}, 4'hd);
    stop();
    want(RAM, E_CLOCK, 1, "66h with a low pulse of 4 ns");
    seed(RAM, E_SETUP, "data 1.5 ns before the clock");
    start(RAM);  mo = 4'hd;  moe = 4'hd;  #8.5;  mo = 4'hc;  #1.5;  sck = 1'b1;  #10;  sck = 1'b0;
    for (int i = 1; i < 8; i = i + 1) tick({3'b110, i == 1 || i == 2 || i == 5 || i == 6}, 4'hd);
    stop();
    want(RAM, E_SETUP, 1, "data 1.5 ns before the clock");
    seed(RAM, E_HOLD, "data gone 1 ns after the clock");
    start(RAM);  mo = 4'hc;  moe = 4'hd;  #10;  sck = 1'b1;  #1;  mo = 4'hd;  #9;  sck = 1'b0;
    for (int i = 1; i < 8; i = i + 1) tick({3'b110, i == 1 || i == 2 || i == 5 || i == 6}, 4'hd);
    stop();
    want(RAM, E_HOLD, 1, "data gone 1 ns after the clock");
    seed(RAM, E_CSSETUP, "CE# low 2 ns before the clock");
    t_css = 0.0;  start(RAM);  mo = 4'hc;  moe = 4'hd;  #2;  sck = 1'b1;  #10;  sck = 1'b0;
    for (int i = 1; i < 8; i = i + 1) tick({3'b110, i == 1 || i == 2 || i == 5 || i == 6}, 4'hd);
    t_css = 10.0;  stop();
    want(RAM, E_CSSETUP, 1, "CE# low 2 ns before the clock");
    seed(RAM, E_CSSETUP, "CLK high when CE# falls");
    sck = 1'b1;  #20;  start(RAM);  sck = 1'b0;  send(8'h66, 1);  stop();
    want(RAM, E_CSSETUP, 1, "CLK high when CE# falls");
    seed(RAM, E_CSHOLD, "CE# high 2.5 ns after the clock");
    start(RAM);  for (int i = 0; i < 7; i = i + 1) tick({3'b110, i == 1 || i == 2 || i == 5 || i == 6}, 4'hd);
    mo = 4'hc;  #10;  sck = 1'b1;  #2.5;  cs[RAM] = 1'b1;  #10;  sck = 1'b0;  moe = 4'h0;  #60;
    want(RAM, E_CSHOLD, 1, "CE# high 2.5 ns after the clock");
    seed(RAM, E_CSHIGH, "CE# high for 17 ns");
    t_cph = 17.0;  cmd(RAM, 8'h66, 1);  t_cph = 60.0;  cmd(RAM, 8'h66, 1);
    want(RAM, E_CSHIGH, 1, "CE# high for 17 ns");
    seed(RAM, E_CUT, "CE# high inside the command");
    start(RAM);  for (int i = 0; i < 3; i = i + 1) tick(4'hc, 4'hd);  stop();
    want(RAM, E_CUT, 1, "CE# high inside the command");
    seed(RAM, E_CUT, "CE# high inside the wait cycles");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  dummies(3, 4);  stop();
    want(RAM, E_CUT, 1, "CE# high inside the wait cycles");
    seed(RAM, E_CUT, "CE# high inside a read byte");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  dummies(6, 4);  tick(4'h0, 4'h0);  stop();
    want(RAM, E_CUT, 1, "CE# high inside a read byte");
    xorv = 8'h11;
    wr(RAM, 8'h38, 1, 24'h000500, 4, 4, 2);
    seed(RAM, E_CUT, "CE# high inside a written byte");
    start(RAM);  send(8'h38, 1);  send(8'h00, 4);  send(8'h05, 4);  send(8'h00, 4);  tick(4'h3, 4'hf);  stop();
    want(RAM, E_CUT, 1, "CE# high inside a written byte");
    rd(RAM, 8'heb, 1, 24'h000500, 4, 8'h00, 0, 6, 4, 2);
    ok(rb[0] !== (pat(24'h000500) ^ xorv), "half a written byte spoils the byte");
    eq8(rb[1], pat(24'h000501) ^ xorv, "the next byte is untouched");
    seed(RAM, E_CMD, "command FFh");
    cmd(RAM, 8'hff, 1);
    want(RAM, E_CMD, 1, "command FFh");
    seed(RAM, E_STATE, "99h alone");
    cmd(RAM, 8'h99, 1);
    want(RAM, E_STATE, 1, "99h alone");
    seed(RAM, E_LONG, "35h with one extra clock");
    start(RAM);  send(8'h35, 1);  tick(4'hc, 4'hd);  stop();
    want(RAM, E_LONG, 1, "35h with one extra clock");
    ok(!u_ram.qpi, "a command with extra clocks is not executed");
    seed(RAM, E_BUS, "controller drives ones into the data of EBh");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  dummies(6, 4);
    for (int i = 0; i < 4; i = i + 1) tick(4'hf, 4'hf);
    stop();
    want(RAM, E_BUS, 1, "controller drives ones into the data of EBh");
    if (HAVE_X) begin
      seed(RAM, E_BUS, "controller releases the lines 0.5 ns too late");
      start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  dummies(5, 4);
      tick(4'h0, 4'hf);  #0.5;  moe = 4'h0;
      for (int i = 0; i < 2; i = i + 1) begin #(hp - ((i == 0) ? 0.5 : 0.0));  sck = 1'b1;  #(hp);  sck = 1'b0;  end
      stop();
      want(RAM, E_BUS, 1, "controller releases the lines 0.5 ns too late");
      seed(RAM, E_XZ, "write data float");
      start(RAM);  send(8'h38, 1);  send(8'h00, 4);  send(8'h05, 4);  send(8'h04, 4);  dummies(2, 4);  stop();
      want(RAM, E_XZ, 1, "write data float");
    end else skipped = skipped + 2;

    // Output timing.
    xorv = 8'h00;  u_ram.poke(32'h00000600, 8'haa);
    hp = 16.0;
    start(RAM);  send(8'h03, 1);  send(8'h00, 1);  send(8'h06, 1);  send(8'h00, 1);
    tick(4'hf, keep);
    eq8({7'd0, rx[1]}, 8'h01, "tACLK: bit 7");
    #1.4;  ok(sd[1] === 1'b1, "RAM output holds for tKOH");
    #2.6;  ok(HAVE_X ? (sd[1] === 1'bx) : (sd[1] === 1'b1), "RAM output undefined between tKOH and tACLK");
    #1.6;  ok(sd[1] === 1'b0, "RAM output valid after tACLK");
    #10.4;
    for (int i = 0; i < 7; i = i + 1) begin sck = 1'b1;  #16;  sck = 1'b0;  #16;  end
    cs[RAM] = 1'b1;  moe = 4'h0;
    #0.1;  if (HAVE_X) ok(sd[1] === 1'bx, "RAM output undefined once CE# is high");
    #5.5;  if (HAVE_X) ok(sd[1] === 1'bz, "RAM output floats after tHZ");
    #60;  hp = 10.0;
    clean("RAM output timing");

    // tCEM: 8 us are allowed, more loses the contents.
    xorv = 8'h11;
    wr(RAM, 8'h38, 1, 24'h000700, 4, 4, 4);
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h07, 4);  send(8'h00, 4);  dummies(6, 4);  recv(rb[0], 4);
    #7500;  stop();
    rd(RAM, 8'heb, 1, 24'h000700, 4, 8'h00, 0, 6, 4, 4);  cmp(24'h000700, 4, SZ, 0, "RAM contents kept below tCEM");
    clean("RAM CE# low for less than 8 us");
    seed(RAM, E_CEM, "CE# low for longer than 8 us");
    lost_before = u_ram.uninit_reads;
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h07, 4);  send(8'h00, 4);  dummies(6, 4);  recv(rb[0], 4);
    #8000;  stop();
    want(RAM, E_CEM, 1, "CE# low for longer than 8 us");
    rd(RAM, 8'heb, 1, 24'h000700, 4, 8'h00, 0, 6, 4, 4);
    ok(rb[0] !== (pat(24'h000700) ^ xorv) && rb[1] !== (pat(24'h000701) ^ xorv), "RAM contents lost beyond tCEM");
    ok(u_ram.uninit_reads > lost_before, "reads of lost bytes are counted");
    wr(RAM, 8'h38, 1, 24'h000700, 4, 4, 2);
    rd(RAM, 8'heb, 1, 24'h000700, 4, 8'h00, 0, 6, 4, 2);  cmp(24'h000700, 2, SZ, 0, "RAM usable again after new writes");
    clean("RAM after the loss");
  endtask

  // The remaining checks of the flash model.
  task test_flash_rare;
    $display("== flash, remaining checks");
    left_in(1, 1'b0, "SPI mode, QE = 0: /HOLD, /WP and /RESET are active");
    seed(IM, E_PINS, "/HOLD falls 2 ns after CLK rises");
    start(IM);  send(8'h03, 1);
    mo = 4'hf;  #10;  sck = 1'b1;  #2;  mo = 4'h7;  #8;  sck = 1'b0;  #20;  mo = 4'hf;  #10;
    u_im.recovery = 1'b1;  stop();  u_im.recovery = 1'b0;
    want(IM, E_PINS, 1, "/HOLD falls 2 ns after CLK rises");
    seed(IM, E_PINS, "/HOLD rises 2 ns after CLK rises");
    start(IM);  send(8'h03, 1);
    mo = 4'hf;  #6;  mo = 4'h7;  #14;  sck = 1'b1;  #2;  mo = 4'hf;  #8;  sck = 1'b0;  #10;
    u_im.recovery = 1'b1;  stop();  u_im.recovery = 1'b0;
    want(IM, E_PINS, 1, "/HOLD rises 2 ns after CLK rises");
    wn = u_im.warnings;
    start(IM);  send(8'h05, 1);  recv(rb[0], 1);  mo = 4'h7;  #10;  cs[IM] = 1'b1;  #5;  moe = 4'h0;  #60;
    ok(u_im.warnings == wn + 1, "/CS rising during /HOLD is a warning");
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h00, "register read after a frame that ended in /HOLD");
    // HOLD/RST = 1 turns /HOLD into /RESET. The line must not float from then on.
    park = 1'b1;
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h11, 1, 8'he0, 8'h00, 1);
    rdreg(IM, 8'h15, 1, 1);  eq8(rb[0], 8'he0, "HOLD/RST set, volatile");
    wn = u_im.warnings;
    mo = 4'h7;  #900;  mo = 4'hf;  #100;
    ok(u_im.warnings == wn + 1, "/RESET low for 900 ns is a warning");
    rdreg(IM, 8'h15, 1, 1);  eq8(rb[0], 8'he0, "no reset by the short pulse");
    mo = 4'h7;  #1000;  mo = 4'hf;  #30000;
    rdreg(IM, 8'h15, 1, 1);  eq8(rb[0], 8'h60, "/RESET low for 1 us resets the volatile registers");
    park = 1'b0;  moe = 4'h0;  #20;
    clean("/RESET");
    seed(IM, E_STATE, "status write while SRL = 1");
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h31, 1, 8'h01, 8'h00, 1);
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h31, 1, 8'h00, 8'h00, 1);
    want(IM, E_STATE, 1, "status write while SRL = 1");
    rdreg(IM, 8'h35, 1, 1);  eq8(rb[0], 8'h01, "the locked register kept its value");
    soft_reset(IM, 1, 30000.0);
    seed(IM, E_STATE, "reset during a status register write");
    cmd(IM, 8'h06, 1);  wrreg(IM, 8'h11, 1, 8'h60, 8'h00, 1);
    soft_reset(IM, 1, 30000.0);
    want(IM, E_STATE, 1, "reset during a status register write");
    rdreg(IM, 8'h05, 1, 1);  eq8(rb[0], 8'h00, "not busy after the reset");

    // Frames cut short in the less usual places.
    cmd(IM, 8'h50, 1);  wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);
    seed(IM, E_CUT, "/CS high inside the mode byte");
    start(IM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h12, 4);  send(8'h34, 4);  tick(4'hf, 4'hf);  stop();
    want(IM, E_CUT, 1, "/CS high inside the mode byte");
    wn = u_im.warnings;
    start(IM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h12, 4);  send(8'h34, 4);  send(8'hff, 4);  dummies(2, 4);  stop();
    ok(u_im.warnings == wn + 1, "/CS high inside the dummy clocks is a warning");
    seed(IQ, E_CUT, "77h without wrap bits");
    start(IQ);  send(8'h77, 1);  dummies(4, 4);  stop();
    want(IQ, E_CUT, 1, "77h without wrap bits");
    seed(IQ, E_CUT, "77h with half of the wrap byte");
    start(IQ);  send(8'h77, 1);  dummies(6, 4);  tick(4'h0, 4'hf);  stop();
    want(IQ, E_CUT, 1, "77h with half of the wrap byte");
    rd(IQ, 8'heb, 1, 24'h001234, 4, 8'hff, 4, 4, 4, 12);  cmp(24'h001234, 12, SZ, 0, "no wrap after the broken 77h");
    wn = u_iq.warnings;
    rd(IQ, 8'heb, 1, 24'h001235, 4, 8'hff, 4, 4, 4, 4);  cmp(24'h001235, 4, SZ, 0, "EBh from an odd address");
    ok(u_iq.warnings == wn + 1, "a quad read from an odd address is a warning");

    // QPI mode of the IM part.
    cmd(IM, 8'h38, 1);
    wn = u_im.warnings;
    rd(IM, 8'heb, 4, 24'h001234, 4, 8'hff, 4, 0, 4, 4);  cmp(24'h001234, 4, SZ, 0, "QPI EBh without C0h, default dummy clocks");
    ok(u_im.warnings == wn + 1, "a QPI read without C0h is a warning");
    seed(IM, E_CUT, "C0h with half of its parameter");
    start(IM);  send(8'hc0, 4);  tick(4'h3, 4'hf);  stop();
    want(IM, E_CUT, 1, "C0h with half of its parameter");
    seed(IM, E_CMD, "page program in QPI mode, not modelled");
    cmd(IM, 8'h02, 4);
    want(IM, E_CMD, 1, "page program in QPI mode, not modelled");
    cmd(IM, 8'hff, 4);
    seed(IM, E_CMD, "DTR read, not modelled");
    cmd(IM, 8'h0d, 1);
    want(IM, E_CMD, 1, "DTR read, not modelled");

    // Contention that begins in the middle of the data.
    u_iq.poke(32'h00000410, 8'h00);  u_iq.poke(32'h00000411, 8'h00);
    seed(IQ, E_BUS, "controller drives IO2 high from the second data clock on");
    start(IQ);  send(8'heb, 1);  send(8'h00, 4);  send(8'h04, 4);  send(8'h10, 4);  send(8'hff, 4);  dummies(5, 4);
    for (int i = 0; i < 3; i = i + 1) tick(4'h4, 4'h4);
    stop();
    want(IQ, E_BUS, 1, "controller drives IO2 high from the second data clock on");
    seed(IQ, 15, "load_bin with a missing file");
    u_iq.load_bin("no_such_file.bin", 32'h0);
    want(IQ, 15, 1, "load_bin with a missing file");

    if (HAVE_X) begin
      seed(IQ, E_XZ, "/CS unknown");
      cs[IQ] = 1'bx;  #20;  cs[IQ] = 1'b1;  #60;
      want(IQ, E_XZ, 1, "/CS unknown");
      seed(IQ, E_XZ, "CLK unknown while selected");
      start(IQ);  send(8'h05, 1);  recv(rb[0], 1);  sck = 1'bx;  #10;  sck = 1'b0;  #10;  stop();
      want(IQ, E_XZ, 1, "CLK unknown while selected");
      // Continuous read: the address may float only if the frame ends with M7-M0.
      rd(IM, 8'heb, 1, 24'h001234, 4, 8'ha5, 4, 4, 4, 3);
      seed(IM, E_XZ, "zeros on IO0 alone in continuous read");
      keep = 4'b0000;  cmd(IM, 8'h00, 1);
      want(IM, E_XZ, 1, "zeros on IO0 alone in continuous read");
      ok(u_im.crm == 2'd1, "M5 unknown: the part stays in continuous read");
      seed(IM, E_XZ, "floating address in continuous read, frame goes on");
      start(IM);  send(8'hff, 1);  dummies(5, 4);  stop();
      keep = 4'b1100;
      want(IM, E_XZ, 1, "floating address in continuous read, frame goes on");
      ok(u_im.crm == 2'd0, "M4 = 1 ended continuous read");
      rd(IM, 8'hbb, 1, 24'h001234, 2, 8'ha5, 2, 0, 2, 3);
      seed(IM, E_XZ, "floating address in continuous dual read, frame goes on");
      start(IM);  for (int i = 0; i < 16; i = i + 1) tick(4'hf, 4'hd);
      dummies(4, 1);  stop();
      want(IM, E_XZ, 1, "floating address in continuous dual read, frame goes on");
      ok(u_im.crm == 2'd0, "continuous dual read ended");
    end else skipped = skipped + 5;
  endtask

  // The remaining checks of the RAM model.
  task test_ram_rare;
    $display("== RAM, remaining checks");
    seed(RAM, E_CUT, "CE# high inside the address");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  stop();
    want(RAM, E_CUT, 1, "CE# high inside the address");
    seed(RAM, E_CUT, "CE# high after the wait cycles, before any data");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  dummies(6, 4);  stop();
    want(RAM, E_CUT, 1, "CE# high after the wait cycles, before any data");
    seed(RAM, E_CUT, "write without data");
    start(RAM);  send(8'h38, 1);  send(8'h00, 4);  send(8'h01, 4);  send(8'h20, 4);  stop();
    want(RAM, E_CUT, 1, "write without data");
    wn = u_ram.warnings;
    u_ram.poke(32'h00000620, 8'h00);  u_ram.poke(32'h00000621, 8'h00);
    rd(RAM, 8'heb, 1, 24'h800620, 4, 8'h00, 0, 6, 4, 1);
    ok(u_ram.warnings == wn + 1, "address bit 23 = 1 is a warning");
    eq8(rb[0], 8'h00, "address bit 23 is ignored");
    seed(RAM, E_BUS, "controller drives SIO2 high from the second data clock on");
    start(RAM);  send(8'heb, 1);  send(8'h00, 4);  send(8'h06, 4);  send(8'h20, 4);  dummies(7, 4);
    for (int i = 0; i < 3; i = i + 1) tick(4'h4, 4'h4);
    stop();
    want(RAM, E_BUS, 1, "controller drives SIO2 high from the second data clock on");
    seed(RAM, 15, "load_bin with a missing file");
    u_ram.load_bin("no_such_file.bin", 32'h0);
    want(RAM, 15, 1, "load_bin with a missing file");
    if (HAVE_X) begin
      seed(RAM, E_XZ, "CE# unknown");
      cs[RAM] = 1'bx;  #20;  cs[RAM] = 1'b1;  #60;
      want(RAM, E_XZ, 1, "CE# unknown");
      seed(RAM, E_XZ, "CLK unknown while selected");
      start(RAM);  send(8'h66, 1);  sck = 1'bx;  #10;  sck = 1'b0;  #10;  stop();
      want(RAM, E_XZ, 1, "CLK unknown while selected");
    end else skipped = skipped + 2;
  endtask

  // Two command frames that meet every limit exactly: chip select set-up css, data
  // set-up su and hold ho, chip select hold chs, chip select high time csh.
  task limit_frames(input int d, input logic [7:0] c, input real css, input real su, input real ho,
                    input real chs, input real csh, input real per);
    logic [7:0] s;
    moe = 4'hd;
    for (int k = 0; k < 2; k = k + 1) begin
      s = c;
      mo = {3'b110, ~s[7]};  cs[d] = 1'b0;
      #(css - su);
      for (int i = 0; i < 8; i = i + 1) begin
        mo[0] = s[7];  #(su);  sck = 1'b1;
        #(ho);  mo[0] = ~s[7];  s = s << 1;
        if (i == 7) begin #(chs - ho);  cs[d] = 1'b1;  #(csh / 2.0);  sck = 1'b0;  #(csh / 2.0);  end
        else begin #(per / 2.0 - ho);  sck = 1'b0;  #(per / 2.0 - su);  end
      end
    end
    moe = 4'h0;  #100;
  endtask

  // Warnings have their own print limit, errors after them are still printed.
  task test_print_limits;
    int np;
    $display("== print limits");
    for (int i = 0; i < 8; i = i + 1) begin
      rd(IQ, 8'heb, 1, 24'h001235, 4, 8'hff, 4, 4, 4, 1);
      rd(RAM, 8'heb, 1, 24'h800120, 4, 8'h00, 0, 6, 4, 1);
    end
    ok(u_iq.warnings > 5 && u_iq.warn_printed == 5, "flash prints five warnings and counts the rest");
    ok(u_ram.warnings > 5 && u_ram.warn_printed == 5, "RAM prints five warnings and counts the rest");
    np = u_iq.printed;
    seed(IQ, E_CMD, "flash error after many warnings");
    cmd(IQ, 8'ha3, 1);
    want(IQ, E_CMD, 1, "flash error after many warnings");
    ok(u_iq.printed == np + 1, "the flash error was printed");
    np = u_ram.printed;
    seed(RAM, E_CMD, "RAM error after many warnings");
    cmd(RAM, 8'hff, 1);
    want(RAM, E_CMD, 1, "RAM error after many warnings");
    ok(u_ram.printed == np + 1, "the RAM error was printed");
  endtask

  task test_limits;
    $display("== all limits met exactly");
    limit_frames(IQ, 8'h66, 3.0, 1.0, 2.0, 3.0, 10.0, 7.520);
    clean("flash at its limits");
    ok(u_iq.rsten, "flash took the command at its limits");
    limit_frames(RAM, 8'h66, 2.5, 2.0, 2.0, 3.0, 18.0, 9.170);
    clean("RAM at its limits");
    ok(u_ram.rsten, "RAM took the command at its limits");
  endtask

  // The parts at their full size, with a small store.
  task test_full_range;
    $display("== full address range");
    for (int unsigned i = 0; i < 4; i = i + 1) begin
      u_iqe.poke(32'h00fffffc + i, pat(24'hfffffc + 24'(i)));
      u_iqe.poke(i, pat(24'(i)));
      u_iqe.poke(32'h00812300 + i, pat(24'h812300 + 24'(i)));
    end
    xorv = 8'h00;
    rd(IQE, 8'heb, 1, 24'hfffffc, 4, 8'hff, 4, 4, 4, 8);
    cmp(24'hfffffc, 8, 32'h01000000, 0, "flash of 16 MiB, EBh over the end of the array");
    rd(IQE, 8'h03, 1, 24'h812300, 1, 8'h00, 0, 0, 1, 4);
    cmp(24'h812300, 4, 32'h01000000, 0, "flash of 16 MiB, 03h in the upper half");
    rd(IQE, 8'h03, 1, 24'h400000, 1, 8'h00, 0, 0, 1, 1);  eq8(rb[0], 8'hff, "flash of 16 MiB, byte never written");
    rd(IQE, 8'h03, 1, 24'habcdef, 1, 8'h00, 0, 0, 1, 4);
    ok({rb[0], rb[1], rb[2], rb[3]} === "W25Q", "flash image loaded by load_bin");
    // An IQ part that has the undocumented mode, left in it: FFh on IO0 ends it.
    u_iqe.set_state(3, 1'b0);
    #100;
    cmd(IQE, 8'hff, 1);
    ok(u_iqe.crm == 2'd0, "FFh ends an undocumented continuous read of the IQ part");
    rd(IQE, 8'h03, 1, 24'habcdef, 1, 8'h00, 0, 0, 1, 4);
    ok({rb[0], rb[1], rb[2], rb[3]} === "W25Q", "IQ part reads normally after it");
    soft_reset(RAME, 1, 0.0);
    hp = 6.0;  xorv = 8'h12;
    rd(RAME, 8'h0b, 1, 24'h700000, 1, 8'h00, 0, 8, 1, 4);
    ok({rb[0], rb[1], rb[2], rb[3]} === "W25Q", "RAM image loaded by load_bin");
    wr(RAME, 8'h38, 1, 24'h7ffff0, 4, 4, 16);
    wr(RAME, 8'h38, 1, 24'h3a5000, 4, 4, 8);
    rd(RAME, 8'heb, 1, 24'h7ffff0, 4, 8'h00, 0, 6, 4, 16);
    cmp(24'h7ffff0, 16, 32'h00800000, 0, "RAM of 8 MiB, last bytes");
    rd(RAME, 8'heb, 1, 24'h3a5000, 4, 8'h00, 0, 6, 4, 8);
    cmp(24'h3a5000, 8, 32'h00800000, 0, "RAM of 8 MiB, middle");
    clean("full range");
    // Two page crossings in one burst. With the real tCEM no burst can be that long.
    seed(RAME, E_PAGE, "linear burst over two page boundaries");
    start(RAME);  send(8'heb, 1);  send(8'h00, 4);  send(8'h03, 4);  send(8'hfe, 4);  dummies(6, 4);
    for (int i = 0; i < 1028; i = i + 1) recv(rb[0], 4);
    stop();
    want(RAME, E_PAGE, 1, "linear burst over two page boundaries");
    hp = 10.0;
    // Icarus only: the store beside the array "mem" has eight pages here, three are used.
    if (HAVE_X) begin
      seed(RAME, 15, "more pages than the pool holds");
      for (int unsigned i = 0; i < 6; i = i + 1) u_rame.poke(32'h00100000 + i * 4096, 8'h01);
      want(RAME, 15, 1, "more pages than the pool holds");
    end else skipped = skipped + 1;
  endtask

  // ---------------------------------------------------------------- sequence
  int fh;

  // Second, short run: +flash_start=2 +psram_start=2 must reach every instance, and a
  // variant without QPI mode must refuse.
  task test_plusargs;
    #1;
    ok(u_im.qpi, "+flash_start=2 puts the IM variant into QPI mode");
    ok(!u_iq.qpi && u_iq.err_by[15] == 1, "+flash_start=2 is refused by the IQ variant");
    ok(u_ram.qpi && u_ram.inited, "+psram_start=2 puts the RAM into QPI mode");
    ok(u_im.errors + u_ram.errors == 0, "no other errors");
    early = 1'b0;
    fill_flash(32'h00001200, 256);
    #100;
    rd(IM, 8'heb, 4, 24'h001234, 4, 8'hff, 4, 0, 4, 4);  cmp(24'h001234, 4, SZ, 0, "QPI EBh straight after the start");
    $display("models_tb: plusargs run, %0d checks, %0d failures", checks, fails);
    if (fails == 0) $display("UNIT PASS models");
    else            $display("UNIT FAIL models");
    $finish;
  endtask

  initial begin
    if ($test$plusargs("flash_start")) test_plusargs();
    for (int i = 0; i < 128; i = i + 1) rb[i] = 8'h00;
    // The image of the IQ part comes from a file, the others are poked.
    fh = $fopen("models_img.hex", "w");
    $fdisplay(fh, "@00001230");
    for (int i = 0; i < 128; i = i + 1) $fdisplay(fh, "%02x", pat(24'h001230 + 24'(i)));
    $fdisplay(fh, "@0000fff0");
    for (int i = 0; i < 16; i = i + 1) $fdisplay(fh, "%02x", pat(24'h00fff0 + 24'(i)));
    $fclose(fh);
    fh = $fopen("models_img.bin", "wb");
    $fwrite(fh, "W25Q");
    $fclose(fh);
    u_iqe.load_bin("models_img.bin", 32'h00abcdef);
    u_rame.load_bin("models_img.bin", 32'h00700000);
    fill_flash(32'h00001200, 256);
    fill_flash(32'h0000fff0, 32);
    $readmemh("models_img.hex", u_iq.mem);

    $display("== power-up");
    #1;
    ok(u_im.qpi && u_im.wrap_on && u_im.sr2 == 8'h02, "START_STATE = 2 and START_WRAP reach the flash");
    ok(u_ram.qpi && u_ram.wrap32 && u_ram.inited, "START_STATE = 2 and START_WRAP32 reach the RAM");
    u_im.set_state(0, 1'b0);
    u_ram.set_state(0, 1'b0);
    ok(!u_im.qpi && u_im.sr2 == 8'h00 && !u_ram.qpi && !u_ram.inited, "set_state(0) is a power-up");
    #5000;
    seed(IQE, E_EARLY, "flash access 5 us after power-up");
    rdreg(IQE, 8'h05, 1, 1);
    want(IQE, E_EARLY, 1, "flash access 5 us after power-up");
    #50000;
    seed(RAME, E_EARLY, "clock running 55 us after power-up of the RAM");
    to_ram = 1'b1;
    sck = 1'b1;  #20;  sck = 1'b0;  #20;
    want(RAME, E_EARLY, 1, "clock running 55 us after power-up of the RAM");
    seed(RAME, E_EARLY, "RAM access 56 us after power-up");
    cmd(RAME, 8'h66, 1);
    want(RAME, E_EARLY, 1, "RAM access 56 us after power-up");
    #100000;
    early = 1'b0;
    clean("power-up of the other parts");
    // Everything is quiet for the other parts until here.
    ok(u_iq.errors + u_im.errors + u_ram.errors == 0, "no errors while idle");

    xorv = 8'h00;
    rd(IQ, 8'h03, 1, 24'h001234, 1, 8'h00, 0, 0, 1, 4);  cmp(24'h001234, 4, SZ, 0, "IQ read between tVSL and tPUW");
    seed(IM, E_EARLY, "write enable before tPUW");
    cmd(IM, 8'h06, 1);
    want(IM, E_EARLY, 1, "write enable before tPUW");
    seed(IM, E_EARLY, "status write before tPUW");
    wrreg(IM, 8'h31, 1, 8'h02, 8'h00, 1);
    want(IM, E_EARLY, 1, "status write before tPUW");
    #(5.0e6);
    test_flash_iq();
    test_flash_im();
    test_flash_left_over();
    test_ram();
    xorv = 8'h00;
    test_short_frames();
    test_flash_errors();
    test_ram_errors();
    xorv = 8'h00;
    test_flash_rare();
    test_ram_rare();
    test_print_limits();
    test_limits();
    test_full_range();
    #1000;
    clean("end of test");

    $display("models_tb: %0d checks, %0d seeded violations, %0d skipped (need X), %0d failures",
             checks, seeded, skipped, fails);
    if (fails == 0) $display("UNIT PASS models: %0d checks, %0d seeded violations", checks, seeded);
    else            $display("UNIT FAIL models");
    $finish;
  end

  initial begin
    #(1.0e9);
    $display("UNIT FAIL models: timeout");
    $finish;
  end
endmodule

`default_nettype wire
