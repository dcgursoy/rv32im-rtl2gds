// Behavioural model of the AP Memory APS6404L-3SQR serial PSRAM, for testbenches.
//
// Written from the data sheet only:
//   [R]  APS6404L-3SQR QSPI PSRAM, "APM SPI 3V PSRAM Datasheet", Rev. 2.7, Jan 05, 2024
// Section, table and figure numbers in the comments refer to it. NOTES.md lists
// every behaviour with its source and every choice the sheet leaves open.

`default_nettype none

// The model is one sequential program per event, so it uses blocking assignments in
// edge-triggered processes and initial values on variables. The parameters for the
// store are used in Icarus only, and some don't-care bits are received but not used.
/* verilator lint_off BLKSEQ */
/* verilator lint_off PROCASSINIT */
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off SYNCASYNCNET */

module spi_psram_model #(
  parameter int unsigned BYTES = 8 * 1024 * 1024,   // power of two, at most 8 MiB
  // State in which the part is found at time 0. +psram_start=<n> overrides it.
  //   0 power-up (tPU runs from time 0, then a reset is needed)
  //   1 initialised, SPI mode        2 initialised, QPI mode
  parameter int          START_STATE  = 0,
  parameter bit          START_WRAP32 = 1'b0,       // 1: C0h was given, 32-byte bursts
  // The sheet does not say whether a reset also restores the linear burst.
  parameter bit          RESET_CLEARS_WRAP = 1'b1,
  // Icarus only: size of the array "mem" and number of 4 KiB pages kept beside
  // it for the addresses above. Verilator uses an associative array instead.
  parameter int unsigned MEM_BYTES  = (BYTES < 1024 * 1024) ? BYTES : 1024 * 1024,
  parameter int unsigned POOL_PAGES = 256,
  parameter int          MAX_PRINT  = 100,             // errors printed; all are counted
  parameter int          MAX_WARN   = 5,               // warnings printed; all are counted
  parameter logic [44:0] EID        = 45'h0,        // the sheet shows no value for EID[44:0]

  // Times in ns, table 10 of section 16.7 unless noted.
  parameter real T_CLK_03   = 30.3,     // 33 MHz: SPI read 03h, and 9Fh by section 9.5
  parameter real T_CLK_Q0B  = 15.1,     // 66 MHz: QPI read 0Bh
  parameter real T_CLK_FAST = 9.17,     // 109 MHz at 3.3 V, all other; 7.5 (133 MHz) at 3.0 V
  parameter real T_CLK_LIN  = 11.9,     // 84 MHz: data transfers in linear burst (9.5, note *)
  parameter real CLK_PW     = 0.45,     // tCH, tCL as a fraction of tCLK(min)
  parameter real T_CPH      = 18.0,     // CE# high between bursts
  parameter real T_CEM      = 8000.0,   // CE# low, maximum, standard grade; 3000 extended grade
  parameter real T_CSP      = 2.5,      // CE# set-up before CLK rise
  parameter real T_CHD      = 3.0,      // CE# hold after CLK rise
  parameter real T_SP       = 2.0,      // data set-up
  parameter real T_HD       = 2.0,      // data hold
  parameter real T_HZ       = 5.5,      // CE# high to output high-Z (max)
  parameter real T_ACLK     = 5.5,      // CLK low to output valid (max)
  parameter real T_KOH      = 1.5,      // output hold after CLK falls (min)
  parameter real T_RST      = 50.0,     // end of the reset command to the next command
  parameter real T_PU       = 150000.0  // section 8: VDD stable to the reset command
) (
  input  wire       cs_n,
  input  wire       sck,
  inout  wire [3:0] sd
);
  timeunit 1ns;
  timeprecision 1ps;

  // ---------------------------------------------------------------- reporting
  // Error classes. err_by[class] counts per class, errors counts all.
  localparam int E_CLOCK   = 0;   // SCK period or pulse width
  localparam int E_SETUP   = 1;   // data set-up
  localparam int E_HOLD    = 2;   // data hold
  localparam int E_CSSETUP = 3;   // chip select set-up
  localparam int E_CSHOLD  = 4;   // chip select hold
  localparam int E_CSHIGH  = 5;   // chip select high time
  localparam int E_EARLY   = 6;   // access before the part is ready
  localparam int E_CUT     = 7;   // chip select rises inside a command, address or byte
  localparam int E_CMD     = 8;   // command does not exist
  localparam int E_STATE   = 9;   // command not allowed in the present state
  localparam int E_BUS     = 10;  // bus contention
  localparam int E_XZ      = 11;  // unknown level where the part samples
  localparam int E_CEM     = 12;  // chip select low for too long, contents lost
  localparam int E_PAGE    = 13;  // more than one page crossing in a burst
  localparam int E_LONG    = 14;  // clocks after the end of a complete command
  localparam int E_CONFIG  = 15;  // wrong use of the model itself

  int errors         = 0;
  int warnings       = 0;         // unclear cases, not violations
  int ignored_frames = 0;         // frames without effect while recovery = 1
  int uninit_reads   = 0;         // bytes read that were never written, or were lost
  int losses         = 0;         // how often the contents were lost
  int err_by [0:15];

  // A testbench sets recovery while the controller runs its start-up sequence
  // blindly, without knowing the mode of the part. Frames that are too short,
  // too long or carry an unknown command are then counted, not reported.
  bit recovery      = 1'b0;
  // The sheet draws the one-byte commands with exactly 8 or 2 clocks and is silent
  // about more. 0: such a command does not execute (the worse case for a controller).
  bit exec_overlong = 1'b0;

  // Separate counters: many warnings must not keep a later error from being printed.
  int printed      = 0;
  int warn_printed = 0;

  task err(input int code, input string msg);
    errors       = errors + 1;
    err_by[code] = err_by[code] + 1;
    if (printed < MAX_PRINT) begin
      printed = printed + 1;
      $display("MODEL ERROR %m %0.3f ns: [%0d] %s", $realtime, code, msg);
    end
  endtask

  task warn(input string msg);
    warnings = warnings + 1;
    if (warn_printed < MAX_WARN) begin
      warn_printed = warn_printed + 1;
      $display("MODEL WARNING %m %0.3f ns: %s", $realtime, msg);
      if (warn_printed == MAX_WARN) $display("MODEL WARNING %m: further warnings are only counted");
    end
  endtask

  // Reports a frame the part ignores, or only counts it during recovery.
  task refuse(input int code, input string msg);
    if (recovery) ignored_frames = ignored_frames + 1;
    else          err(code, msg);
  endtask

  // Half a picosecond: real subtraction must not turn an exact limit into a violation.
  localparam real EPS = 0.0005;

  // ------------------------------------------------------------------ outputs
  logic [3:0] o_val  = 4'h0;
  logic [3:0] o_en   = 4'h0;
  bit         dead   = 1'b1;        // CE# is high: levels are no longer defined
  bit         turn_chk = 1'b0, conf_chk = 1'b0;
  logic [3:0] turn_lanes = 4'h0;

  // The level shown while the sheet gives no valid output. Verilator has no X:
  // there the complement of the coming value makes a sample taken too early wrong.
  function logic [3:0] undef(input logic [3:0] v);
`ifdef VERILATOR
    undef = ~v;
`else
    undef = 4'bxxxx;
`endif
  endfunction

  wire [3:0] drv_val = dead ? undef(o_val) : o_val;
  assign sd[0] = o_en[0] ? drv_val[0] : 1'bz;
  assign sd[1] = o_en[1] ? drv_val[1] : 1'bz;
  assign sd[2] = o_en[2] ? drv_val[2] : 1'bz;
  assign sd[3] = o_en[3] ? drv_val[3] : 1'bz;

  function bit is_xz(input logic v);
    is_xz = (v !== 1'b0) && (v !== 1'b1);     // always 0 in Verilator
  endfunction

  // ------------------------------------------------------------------ storage
  // "mem" can be filled with $readmemh or by assignment in both simulators. In
  // Icarus that reaches the first MEM_BYTES; poke() and load_bin() reach all
  // addresses in both. No loop ever runs over the whole array.
  // A 1 KiB page is valid if its generation is the current one. Losing the contents
  // only increments the generation; a page is cleared when it is next written.
  localparam int unsigned AMASK = BYTES - 1;

`ifdef __ICARUS__
  logic [7:0]  mem  [0:MEM_BYTES-1];
  logic [7:0]  pool [0:POOL_PAGES*4096-1];
  int unsigned page_slot [0:2047];       // 0: no storage yet, n: slot n-1 of the pool
  int unsigned slots_used = 0;
`else
  logic [7:0]  mem [int unsigned];
`endif
  int unsigned page_gen [0:8191];
  int unsigned cur_gen = 0;

  task raw_put(input int unsigned a, input logic [7:0] d);
`ifdef __ICARUS__
    if (a < MEM_BYTES) mem[a] = d;
    else begin
      if (page_slot[a >> 12] == 0) begin
        if (slots_used == POOL_PAGES) begin
          err(E_CONFIG, "page pool of the model is full, raise POOL_PAGES or MEM_BYTES");
        end else begin
          slots_used         = slots_used + 1;
          page_slot[a >> 12] = slots_used;
        end
      end
      if (page_slot[a >> 12] != 0) pool[(page_slot[a >> 12] - 1) * 4096 + (a & 4095)] = d;
    end
`else
    mem[a] = d;
`endif
  endtask

  task raw_clear(input int unsigned a);
`ifdef __ICARUS__
    if (a < MEM_BYTES || page_slot[a >> 12] != 0) raw_put(a, 8'hxx);
`else
    if (mem.exists(a) != 0) mem.delete(a);
`endif
  endtask

  task poke(input int unsigned a_in, input logic [7:0] d);
    int unsigned a;
    a = a_in & AMASK;
    if (page_gen[a >> 10] != cur_gen) begin
      for (int unsigned i = 0; i < 1024; i = i + 1) raw_clear((a & ~32'd1023) + i);
      page_gen[a >> 10] = cur_gen;
    end
    raw_put(a, d);
  endtask

  // 1 if the byte holds something the testbench or the controller wrote.
  function bit known(input int unsigned a_in);
    int unsigned a;
    a = a_in & AMASK;
    if (page_gen[a >> 10] != cur_gen) known = 1'b0;
`ifdef __ICARUS__
    else if (a < MEM_BYTES)           known = ((^mem[a]) !== 1'bx);
    else if (page_slot[a >> 12] == 0) known = 1'b0;
    else known = ((^pool[(page_slot[a >> 12] - 1) * 4096 + (a & 4095)]) !== 1'bx);
`else
    else known = (mem.exists(a) != 0);
`endif
  endfunction

  // The sheet promises nothing about bytes never written: X, and in Verilator a
  // value that depends on the address so that nobody can rely on zeros.
  function logic [7:0] peek(input int unsigned a_in);
    int unsigned a;
    a = a_in & AMASK;
    if (!known(a)) begin
`ifdef VERILATOR
      peek = 8'ha5 ^ a[7:0] ^ {a[11:8], a[15:12]} ^ cur_gen[7:0];
`else
      peek = 8'hxx;
`endif
    end
`ifdef __ICARUS__
    else if (a < MEM_BYTES) peek = mem[a];
    else                    peek = pool[(page_slot[a >> 12] - 1) * 4096 + (a & 4095)];
`else
    else peek = mem[a];
`endif
  endfunction

  // Loads a binary file at any address.
  task load_bin(input string file, input int unsigned base);
    int fd, c;
    int unsigned a;
    fd = $fopen(file, "rb");
    if (fd == 0) err(E_CONFIG, "load_bin cannot open the file");
    else begin
      a = base;
      c = $fgetc(fd);
      while (c >= 0) begin
        poke(a, c[7:0]);
        a = a + 1;
        c = $fgetc(fd);
      end
      $fclose(fd);
    end
  endtask

  // ------------------------------------------------------------- device state
  bit  qpi    = 1'b0;               // section 11.3, 13.3
  bit  wrap32 = 1'b0;               // section 10, default is linear burst
  bit  rsten  = 1'b0;               // 66h was the previous command
  bit  inited = 1'b0;               // the reset after power-up was given
  bit  id_ok  = 1'b0;               // no command since the last reset: 9Fh is allowed
  real t_pu_end = 0.0;
  real t_ready  = -1.0e9;           // end of tRST

  // ------------------------------------------------------------- frame state
  localparam logic [2:0] P_CMD = 3'd0, P_ADDR = 3'd1, P_WAIT = 3'd3,
                         P_DOUT = 3'd4, P_DIN = 3'd5, P_DONE = 3'd6, P_IGN = 3'd7;

  bit          sel      = 1'b0;     // selected, as seen by the model
  logic [2:0]  phase    = P_CMD;
  int          width    = 1;        // lines used by the present input phase
  int          d_w      = 1;        // lines used by the data phase
  int          n_wait   = 0;        // wait cycles
  bit          is_wr    = 1'b0;
  bit          is_id    = 1'b0;
  int          bitcnt   = 0;
  int          nclk     = 0;        // rising edges in this frame
  int          extra    = 0;        // clocks after a complete one-byte command
  int          data_bits = 0;       // data bits transferred, in either direction
  int          crossings = 0;       // page crossings of this burst
  logic [23:0] sh       = '0;
  logic [7:0]  cmd      = 8'h00;
  logic [22:0] addr     = '0;       // address of the byte in progress at the pins
  logic [22:0] raddr    = '0;       // address of the next byte to fetch
  bit          addr_x   = 1'b0;
  int          out_left = 0;
  int          out_idx  = 0;
  logic [7:0]  out_sh   = 8'h00;
  bit          launched = 1'b0;
  real         lim      = T_CLK_FAST;
  bit          rep_clk = 1'b0, rep_su = 1'b0, rep_hd = 1'b0, rep_xz = 1'b0, rep_bus = 1'b0;
  bit          rep_pu_clk = 1'b0, rep_pu_io = 1'b0;

  real t_rise = -1.0e9, t_fall = -1.0e9;          // last SCK edges
  real t_cs_fall = -1.0e9, t_cs_rise = -1.0e9;
  real t_frise = 0.0;                             // last SCK rise of this frame
  real min_per = 1.0e9, min_hi = 1.0e9, min_lo = 1.0e9;
  real t_chg  [0:3];                              // last change of each line
  real t_samp [0:3];                              // last edge that sampled each line

  // --------------------------------------------------------------- contention
  // True when somebody else drives the line with full strength. Icarus can print
  // the strength of a net, which tells a driver from a pull-up. Verilator shows a
  // driven 0 like a released line, so only a 1 could be seen there and a pull-up
  // would look the same: the check is left to the comparison in "conflict" below.
  function bit ext_driven(input int i);
`ifdef __ICARUS__
    logic [23:0] s;
    case (i)
      0:       $sformat(s, "%v", sd[0]);
      1:       $sformat(s, "%v", sd[1]);
      2:       $sformat(s, "%v", sd[2]);
      default: $sformat(s, "%v", sd[3]);
    endcase
    ext_driven = (s[23:16] == "S");
`else
`ifdef VERILATOR
    ext_driven = 1'b0;
`else
    ext_driven = (sd[i] !== 1'bz);
`endif
`endif
  endfunction

  // A line that does not show the level the model drives has a second driver. After
  // CE# rises the level is undefined for up to tHZ, there the X on the line has to
  // show the conflict.
  wire [3:0] conflict;
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_line
      assign conflict[g] = o_en[g] && !dead && !is_xz(drv_val[g]) && (sd[g] !== drv_val[g]);
      always @(posedge sd[g] or negedge sd[g]) line_changed(g);
    end
  endgenerate

  // Zero-width glitches while the net settles are filtered by a short delay.
  localparam real T_FILTER = 0.1;
  always @(posedge conflict[0] or posedge conflict[1] or posedge conflict[2] or posedge conflict[3])
    conf_chk <= #(T_FILTER) ~conf_chk;
  always @(posedge conf_chk or negedge conf_chk)
    if (conflict != 4'h0 && !rep_bus) begin
      rep_bus = 1'b1;
      err(E_BUS, "a line is driven against the memory output");
    end

  // Figures 8, 14 and 15 show the lines high-impedance during the wait cycles. They
  // are checked just after the falling edge that launches the first data, before the
  // model turns its own drivers on.
  always @(posedge turn_chk or negedge turn_chk)
    for (int i = 0; i < 4; i = i + 1)
      if (turn_lanes[i] && ext_driven(i) && !rep_bus) begin
        rep_bus = 1'b1;
        err(E_BUS, "the controller still drives a line when the data phase starts");
      end

  // ------------------------------------------------------------------- inputs
  task line_changed(input int i);
    if (sel && !rep_hd && ($realtime - t_samp[i] < T_HD - EPS)) begin
      rep_hd = 1'b1;
      err(E_HOLD, "data changed less than tHD after the sampling edge");
    end
    t_chg[i] = $realtime;
    // Section 8: the lines should stay low until tPU is over. A floating line is not
    // reported, it depends on the board.
    if ($realtime > 0.0 && $realtime < t_pu_end - EPS && sd[i] === 1'b1 && !rep_pu_io) begin
      rep_pu_io = 1'b1;
      warn("an SIO line went high before the 150 us after power-up were over (section 8)");
    end
  endtask

  // Samples w lines into sh. care = 0: the sheet calls the bits "don't care".
  task take(input int w, input bit care);
    for (int i = 0; i < w; i = i + 1)
      if (care) begin
        if (is_xz(sd[i]) && !rep_xz) begin
          rep_xz = 1'b1;
          // An SPI frame leaves SIO1 floating, and a part left in QPI mode samples it.
          // No controller can avoid that, so recovery covers the command byte.
          if (phase == P_CMD) refuse(E_XZ, "unknown or floating level in the command");
          else                err(E_XZ, "unknown or floating level at the sampling edge");
        end
        if (($realtime - t_chg[i] < T_SP - EPS) && !rep_su) begin
          rep_su = 1'b1;
          err(E_SETUP, "data changed less than tSP before the sampling edge");
        end
        t_samp[i] = $realtime;
      end
    if (w == 1) sh = {sh[22:0], sd[0]};
    else        sh = {sh[19:0], sd};
    bitcnt = bitcnt + w;
  endtask

  // ----------------------------------------------------------------- commands
  task set_xfer(input int aw, input int waits, input int dw, input bit wr);
    phase = P_ADDR;  width = aw;  n_wait = waits;  d_w = dw;  is_wr = wr;
    // Section 9.5, note *: linear burst limits every data transfer to 84 MHz.
    lim = wrap32 ? T_CLK_FAST : T_CLK_LIN;
  endtask

  task decode(input logic [7:0] c);
    cmd    = c;
    bitcnt = 0;
    is_id  = 1'b0;
    lim    = T_CLK_FAST;
    if (c != 8'h99) rsten = 1'b0;                    // section 14: any other command cancels 66h
    if ((^c) === 1'bx) phase = P_IGN;                // already reported by take()
    else if (!inited && c != 8'h66 && c != 8'h99) begin
      phase = P_IGN;
      refuse(E_STATE, $sformatf("command %02x before the reset that must follow power-up", c));
    end else begin
      if (!qpi)
        case (c)                                     // section 9.5, SPI columns
          8'h03: begin set_xfer(1, 0, 1, 1'b0); lim = T_CLK_03; end
          8'h0b: set_xfer(1, 8, 1, 1'b0);
          8'heb: set_xfer(4, 6, 4, 1'b0);
          8'h02: set_xfer(1, 0, 1, 1'b1);
          8'h38: set_xfer(4, 0, 4, 1'b1);
          8'h9f: begin
            set_xfer(1, 0, 1, 1'b0);
            lim   = T_CLK_03;
            is_id = 1'b1;
            // Section 12: only as part of the initialisation, right after the reset.
            if (!id_ok) err(E_STATE, "9Fh is only allowed directly after a reset");
          end
          8'h35, 8'h66, 8'h99, 8'hc0: phase = P_DONE;
          8'hf5: begin phase = P_IGN; refuse(E_STATE, "F5h is available in QPI mode only"); end
          default: begin phase = P_IGN; refuse(E_CMD, $sformatf("command %02x does not exist", c)); end
        endcase
      else
        case (c)                                     // section 9.5, QPI columns
          8'h0b: begin set_xfer(4, 4, 4, 1'b0); lim = T_CLK_Q0B; end
          8'heb: set_xfer(4, 6, 4, 1'b0);
          8'h02, 8'h38: set_xfer(4, 0, 4, 1'b1);
          8'hf5, 8'h66, 8'h99, 8'hc0: phase = P_DONE;
          8'h03, 8'h35, 8'h9f: begin
            phase = P_IGN;
            refuse(E_STATE, $sformatf("command %02x is available in SPI mode only", c));
          end
          default: begin phase = P_IGN; refuse(E_CMD, $sformatf("command %02x does not exist", c)); end
        endcase
      if (c != 8'h9f && c != 8'h66 && c != 8'h99) id_ok = 1'b0;
    end
  endtask

  task do_command;
    bit run;
    run = 1'b1;
    if (extra != 0) begin
      refuse(E_LONG, $sformatf("%0d clocks after the complete command %02x", extra, cmd));
      run = exec_overlong;
    end
    if (run)
      case (cmd)
        8'h35: qpi    = 1'b1;
        8'hf5: qpi    = 1'b0;
        8'hc0: wrap32 = !wrap32;
        8'h66: rsten  = 1'b1;
        8'h99:
          if (rsten) begin                           // section 14: back to SPI standby
            qpi     = 1'b0;
            if (RESET_CLEARS_WRAP) wrap32 = 1'b0;
            inited  = 1'b1;
            id_ok   = 1'b1;
            t_ready = $realtime + T_RST;
          end else refuse(E_STATE, "99h without 66h directly before it, no reset");
        default: ;
      endcase
    if (cmd == 8'h99) rsten = 1'b0;
  endtask

  // Next address of a burst, section 9.2 and 10.
  function logic [22:0] bump(input logic [22:0] a);
    logic [22:0] n;
    n = a + 23'd1;
    if (wrap32) bump = {a[22:5], n[4:0]};
    else        bump = n & AMASK[22:0];
  endfunction

  // One byte has gone over the pins. A linear burst may cross a page once.
  task byte_done;
    logic [22:0] n;
    n = bump(addr);
    if (!wrap32 && addr[9:0] == 10'h3ff) crossings = crossings + 1;
    addr = n;
  endtask

  // Called when the first bits of a byte are transferred after a crossing.
  task check_page;
    if (crossings > 1) begin
      err(E_PAGE, "a linear burst crossed a page boundary more than once");
      crossings = -1000;                             // once per burst
    end
  endtask

  // --------------------------------------------------------------- chip select
  int frame_id = 0, cem_id = 0;

  task cs_fall;
    if ($realtime - t_cs_rise < T_CPH - EPS) err(E_CSHIGH, "CE# high shorter than tCPH");
    // Figure 20 and all others show CLK low when CE# falls. Clock mode 3 is not described.
    if (sck !== 1'b0) err(E_CSSETUP, "CLK is not low when CE# falls");
    t_cs_fall = $realtime;
    sel = 1'b1;  dead = 1'b0;
    frame_id = frame_id + 1;
    cem_id  <= #(T_CEM + 2.0 * EPS) frame_id;        // arrives if CE# is still low then
    nclk = 0;  bitcnt = 0;  extra = 0;  data_bits = 0;  crossings = 0;  out_left = 0;  out_idx = 0;
    launched = 1'b0;  addr_x = 1'b0;  sh = '0;  lim = T_CLK_FAST;
    rep_clk = 1'b0; rep_su = 1'b0; rep_hd = 1'b0; rep_xz = 1'b0; rep_bus = 1'b0;
    min_per = 1.0e9;  min_hi = 1.0e9;  min_lo = 1.0e9;
    for (int i = 0; i < 4; i = i + 1) t_samp[i] = -1.0e9;
    phase = P_CMD;
    width = qpi ? 4 : 1;
    if ($realtime < t_pu_end - EPS) begin
      phase = P_IGN;
      err(E_EARLY, "CE# low before the 150 us after power-up are over");
    end
  endtask

  // Section 9.6: a CE# that stays low blocks the refresh and causes memory failure.
  // The sheet does not say which bytes survive, so none do.
  always @(cem_id)
    if (sel && cem_id == frame_id) begin
      err(E_CEM, "CE# low for longer than tCEM, contents lost");
      cur_gen = cur_gen + 1;
      losses  = losses + 1;
    end

  task cs_rise;
    t_cs_rise = $realtime;
    sel  = 1'b0;
    dead = 1'b1;
    o_en <= #(T_HZ) 4'h0;
    if (nclk > 0) begin
      if ($realtime - t_rise < T_CHD - EPS) err(E_CSHOLD, "CE# rose less than tCHD after CLK rise");
      if (phase == P_CMD) check_clock();
      case (phase)
        P_CMD: begin
          // Less than eight bits are no command. The sheet does not discuss it.
          rsten = 1'b0;
          refuse(E_CUT, $sformatf("CE# rose after %0d clocks, inside the command byte", nclk));
        end
        P_ADDR: refuse(E_CUT, "CE# rose inside the address");
        P_WAIT: refuse(E_CUT, "CE# rose inside the wait cycles");
        P_DOUT:
          if (data_bits == 0)          refuse(E_CUT, "CE# rose before the first data bit");
          else if (data_bits % 8 != 0) refuse(E_CUT, "CE# rose inside a byte that is being read");
        P_DIN:
          if (data_bits == 0) refuse(E_CUT, "write without data");
          else if (data_bits % 8 != 0) begin
            refuse(E_CUT, "CE# rose inside a byte that is being written, that byte is undefined");
            if (!addr_x) poke({9'd0, addr}, {2{undef(sh[3:0])}});
          end
        P_DONE:  do_command();
        default: ;
      endcase
    end
  endtask

  // --------------------------------------------------------------------- clock
  // The limit belongs to the whole command, so it is applied to the fastest clock
  // seen since CE# fell as soon as the command is known.
  task check_clock;
    if (!rep_clk && (min_per < lim - EPS || min_hi < CLK_PW * lim - EPS || min_lo < CLK_PW * lim - EPS)) begin
      rep_clk = 1'b1;
      err(E_CLOCK, $sformatf("command %02x: SCK period %0.3f, high %0.3f, low %0.3f ns, minimum period %0.3f ns",
                             cmd, min_per, min_hi, min_lo, lim));
    end
  endtask

  task sck_rise;
    if ($realtime < t_pu_end - EPS && !rep_pu_clk) begin
      rep_pu_clk = 1'b1;
      err(E_EARLY, "CLK toggles before the 150 us after power-up are over (section 8)");
    end
    if (sel) begin
      if (nclk == 0) begin
        if ($realtime - t_cs_fall < T_CSP - EPS) err(E_CSSETUP, "CLK rose less than tCSP after CE# fell");
        // Figures 18 and 19 measure tRST up to the first rising CLK edge.
        if ($realtime < t_ready - EPS) begin
          phase = P_IGN;
          err(E_EARLY, "command less than tRST after the reset, ignored");
        end
      end else begin
        if ($realtime - t_frise < min_per) min_per = $realtime - t_frise;
        if ($realtime - t_fall  < min_lo)  min_lo  = $realtime - t_fall;
      end
      nclk    = nclk + 1;
      t_frise = $realtime;
      case (phase)
        P_CMD: begin
          take(width, 1'b1);
          if (bitcnt == 8) decode(sh[7:0]);
        end
        P_ADDR: begin
          take(width, !is_id);                       // figure 13: the address of 9Fh is "don't care"
          if (bitcnt == 24) begin
            bitcnt = 0;
            addr_x = ((^sh) === 1'bx);
            addr   = sh[22:0] & AMASK[22:0];
            raddr  = addr;
            if (sh[23] === 1'b1 && !is_id) warn("address bit 23 is 1, the part uses A[22:0] (section 9.1)");
            if (n_wait != 0) phase = P_WAIT;
            else             phase = is_wr ? P_DIN : P_DOUT;
          end
        end
        P_WAIT: begin
          bitcnt = bitcnt + 1;
          if (bitcnt == n_wait) begin bitcnt = 0; phase = P_DOUT; end
        end
        P_DOUT: begin
          if (!is_id && data_bits % 8 == 0) check_page();
          data_bits = data_bits + d_w;
          if (!is_id && data_bits % 8 == 0) byte_done();
        end
        P_DIN: begin
          if (data_bits % 8 == 0) check_page();
          take(d_w, 1'b1);
          data_bits = data_bits + d_w;
          if (data_bits % 8 == 0) begin
            if (!addr_x) poke({9'd0, addr}, sh[7:0]);
            byte_done();
          end
        end
        P_DONE:  extra = extra + 1;
        default: ;
      endcase
      if (phase != P_CMD) check_clock();
    end
    t_rise = $realtime;
  endtask

  task next_byte(output logic [7:0] b);
    if (is_id) begin
      // Figure 13: MF ID 0Dh, KGD 5Dh, EID[47:45] = 010 for this density, EID[44:0].
      case (out_idx)
        0:       b = 8'h0d;
        1:       b = 8'h5d;
        2:       b = {3'b010, EID[44:40]};
        3:       b = EID[39:32];
        4:       b = EID[31:24];
        5:       b = EID[23:16];
        6:       b = EID[15:8];
        7:       b = EID[7:0];
        default: b = {2{undef(4'h0)}};
      endcase
    end else if (addr_x) b = {2{undef(4'h0)}};
    else begin
      b = peek({9'd0, raddr});
      if (!known({9'd0, raddr})) uninit_reads = uninit_reads + 1;
      raddr = bump(raddr);
    end
    out_idx = out_idx + 1;
  endtask

  // Data leave on the falling edge (sections 11.1, 13.1): the old level holds for
  // tKOH, the new one is valid after tACLK, in between the line is undefined
  // (figure 21).
  task sck_fall;
    logic [3:0] lanes, v;
    if (sel) begin
      if (nclk > 0 && $realtime - t_frise < min_hi) min_hi = $realtime - t_frise;
      if (phase == P_DOUT) begin
        if (out_left == 0) begin
          next_byte(out_sh);
          out_left = 8;
        end
        if (d_w == 1) begin lanes = 4'b0010; v = {2'b00, out_sh[7], 1'b0}; end   // SO is SIO1
        else          begin lanes = 4'b1111; v = out_sh[7:4]; end
        out_sh   = out_sh << d_w;
        out_left = out_left - d_w;
        if (!launched) begin
          launched   = 1'b1;
          turn_lanes = lanes;
          turn_chk  <= #(T_FILTER) ~turn_chk;
        end
        o_val <= #(T_KOH) undef(v);
        o_en  <= #(T_KOH) lanes;
        o_val <= #(T_ACLK) v;
      end
    end
    t_fall = $realtime;
  endtask

  // One process for both signals, so that the order of simultaneous edges is the
  // same in every simulator: chip select first.
  logic cs_q = 1'b1, sck_q = 1'b0;
  always @(posedge cs_n or negedge cs_n or posedge sck or negedge sck) begin
    if (cs_n !== cs_q) begin
      if ($realtime > 0.0 && is_xz(cs_n)) err(E_XZ, "CE# is unknown or floating");
      if (sel && cs_n !== 1'b0)       cs_rise();
      else if (!sel && cs_n === 1'b0) cs_fall();
      cs_q = cs_n;
    end
    if (sck !== sck_q) begin
      if (sel && is_xz(sck)) err(E_XZ, "CLK is unknown or floating while CE# is low");
      if (sck === 1'b1)                        sck_rise();
      else if (sck === 1'b0 && sck_q === 1'b1) sck_fall();
      sck_q = sck;
    end
  end

  // ------------------------------------------------------------------ start-up
  // Puts the part into one of the states listed at START_STATE. A testbench can call
  // it again while CE# is high, for example when only the controller is reset. The
  // contents stay, except in state 0, which is a new power-up.
  task set_state(input int n, input bit wrap);
    t_ready = -1.0e9;
    rsten   = 1'b0;
    id_ok   = 1'b0;
    qpi     = (n == 2);
    inited  = (n != 0);
    wrap32  = wrap;
    if (n == 0) begin
      t_pu_end   = $realtime + T_PU;
      rep_pu_clk = 1'b0;
      rep_pu_io  = 1'b0;
      if ($realtime > 0.0) cur_gen = cur_gen + 1;    // an image loaded at time 0 stays
    end else t_pu_end = 0.0;
  endtask

  int start;
  initial begin
    for (int i = 0; i < 4; i = i + 1) begin t_chg[i] = -1.0e9; t_samp[i] = -1.0e9; end
    start = START_STATE;
    if ($value$plusargs("psram_start=%d", start)) $display("%m: start state %0d from +psram_start", start);
    if ((BYTES & (BYTES - 1)) != 0 || BYTES > 8 * 1024 * 1024 || BYTES < 4096)
      err(E_CONFIG, "BYTES must be a power of two from 4 KiB to 8 MiB");
    set_state(start, START_WRAP32);
  end
endmodule

/* verilator lint_on BLKSEQ */
/* verilator lint_on PROCASSINIT */
/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on SYNCASYNCNET */
`default_nettype wire
