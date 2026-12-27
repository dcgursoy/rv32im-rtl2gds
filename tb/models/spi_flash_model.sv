// Behavioural model of the Winbond W25Q128JV serial flash, for testbenches.
//
// Written from the data sheets only:
//   [M]  W25Q128JV      Revision M, December 24, 2024  (ordering variants IQ, IN, JQ)
//   [D]  W25Q128JV-DTR  Revision D, February 4, 2025   (ordering variants IM, JM)
// Section numbers in the comments name the sheet with these letters. NOTES.md
// lists every behaviour with its source and every choice the sheets leave open.
//
// QE_FIXED = 1 is the IQ part of [M]: QE reads 1 and cannot be changed, there is
// no QPI mode and no description of a continuous-read mode. QE_FIXED = 0 is the IM
// part of [D]: QE is writable, and the part has both modes. [M] still calls M7-M0
// "continuous read mode" bits in two notes, so HAS_CRM = 1 may be set for the IQ
// part to find out whether a controller would survive silicon that has the mode.
//
// The model is read-only for the array: program and erase commands exist in the
// part but are reported as "not modelled".

`default_nettype none

// The model is one sequential program per event, so it uses blocking assignments in
// edge-triggered processes and initial values on variables. The parameters for the
// store are used in Icarus only, and some don't-care bits are received but not used.
/* verilator lint_off BLKSEQ */
/* verilator lint_off PROCASSINIT */
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off SYNCASYNCNET */

module spi_flash_model #(
  parameter int unsigned BYTES    = 16 * 1024 * 1024,  // power of two, at most 16 MiB
  parameter bit          QE_FIXED = 1'b1,
  parameter bit          QE_INIT  = 1'b1,
  parameter bit          HAS_QPI  = !QE_FIXED,         // [D] 6.1.4; absent from [M] table 8.1.2
  parameter bit          HAS_CRM  = !QE_FIXED,         // [D] 8.2.11, 8.2.13; absent from [M]
  // State in which the part is found at time 0. +flash_start=<n> overrides it.
  //   0 power-up (tVSL and tPUW run from time 0)      1 SPI mode, ready
  //   2 QPI mode                                      3 continuous read after EBh, SPI mode
  //   4 continuous read after EBh, QPI mode           5 power-down (SPI mode)
  //   6 continuous read after BBh, SPI mode
  parameter int          START_STATE = 0,
  parameter bit          START_WRAP  = 1'b0,           // 1: 8-byte burst wrap (77h) left enabled
  // Icarus only: size of the array "mem" and number of 4 KiB pages kept beside
  // it for the addresses above. Verilator uses an associative array instead.
  parameter int unsigned MEM_BYTES  = (BYTES < 1024 * 1024) ? BYTES : 1024 * 1024,
  parameter int unsigned POOL_PAGES = 256,
  parameter int          MAX_PRINT  = 100,             // errors printed; all are counted
  parameter int          MAX_WARN   = 5,               // warnings printed; all are counted

  // Times in ns. AC tables: [M] 9.6 and [D] 9.6, the numbers are the same.
  parameter real T_CLK_03  = 20.0,     // fR 50 MHz, Read Data (03h)
  parameter real T_CLK_FR  = 7.519,    // FR 133 MHz, all other instructions, 3.0 V to 3.6 V
  parameter real T_CLK_Q2  = 20.0,     // [D] 8.2.35: QPI reads, 2 dummy clocks, 50 MHz
  parameter real T_CLK_Q4  = 12.5,     // [D] 8.2.35: 4 dummy clocks, 80 MHz
  parameter real T_CLK_Q6  = 9.615,    // [D] 8.2.35: 6 dummy clocks, 104 MHz
  parameter real T_CLK_Q8  = 7.519,    // [D] 8.2.35: 8 dummy clocks, 133 MHz
  parameter real CLK_PW    = 0.45,     // tCLH, tCLL, tCRLH, tCRLL as a fraction of 1/fc(max)
  parameter real T_SLCH    = 3.0,      // /CS active set-up before CLK rise
  parameter real T_CHSL    = 3.0,      // CLK rise to /CS fall
  parameter real T_DVCH    = 1.0,      // data in set-up
  parameter real T_CHDX    = 2.0,      // data in hold
  parameter real T_CHSH    = 3.0,      // CLK rise to /CS rise
  parameter real T_SHCH    = 3.0,      // /CS rise to the next CLK rise
  parameter real T_SHSL1   = 10.0,     // /CS high after a read
  parameter real T_SHSL2   = 50.0,     // /CS high after erase, program or write
  parameter real T_SHQZ    = 7.0,      // output disable time (max)
  parameter real T_CLQV    = 6.0,      // CLK low to output valid (max)
  parameter real T_CLQX    = 1.5,      // output hold time (min)
  parameter real T_HLCH    = 5.0,      // /HOLD low before CLK rise       ([D] only)
  parameter real T_CHHH    = 5.0,      // CLK rise to /HOLD high          ([D] only)
  parameter real T_HHCH    = 5.0,      // /HOLD high before CLK rise      ([D] only)
  parameter real T_CHHL    = 5.0,      // CLK rise to /HOLD low           ([D] only)
  parameter real T_HHQX    = 7.0,      // /HOLD high to output low-Z      ([D] only)
  parameter real T_HLQZ    = 12.0,     // /HOLD low to output high-Z      ([D] only)
  parameter real T_WHSL    = 20.0,     // /WP set-up before /CS low
  parameter real T_SHWL    = 100.0,    // /WP hold after /CS high
  parameter real T_DP      = 3000.0,   // /CS high to power-down
  parameter real T_RES1    = 3000.0,   // release from power-down, no ID read
  parameter real T_RES2    = 1800.0,   // release from power-down after an ID read
  parameter real T_RST     = 30000.0,  // /CS high to next instruction after reset
  parameter real T_RESET   = 1000.0,   // /RESET low time
  parameter real T_W       = 15.0e6,   // write status register time (max; typical 10 ms)
  parameter real T_VSL     = 20000.0,  // [M] 9.3, [D] 9.3: VCC(min) to /CS low
  parameter real T_PUW     = 5.0e6     // [M] 9.3, [D] 9.3: delay before write instructions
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
  localparam int E_CSHOLD  = 4;   // chip select hold, and SCK edges close to a deselected part
  localparam int E_CSHIGH  = 5;   // chip select high time
  localparam int E_EARLY   = 6;   // access before the part is ready
  localparam int E_CUT     = 7;   // chip select rises inside a command, address or byte
  localparam int E_CMD     = 8;   // command does not exist or is not modelled
  localparam int E_STATE   = 9;   // command not allowed in the present state
  localparam int E_BUS     = 10;  // bus contention
  localparam int E_XZ      = 11;  // unknown level where the part samples
  localparam int E_MODE    = 12;  // mode byte M7-M0
  localparam int E_PINS    = 13;  // /HOLD, /WP timing
  localparam int E_LONG    = 14;  // clocks after the end of a complete command
  localparam int E_CONFIG  = 15;  // wrong use of the model itself

  int errors         = 0;
  int warnings       = 0;         // recommendations and unclear cases, not violations
  int ignored_frames = 0;         // frames without effect while recovery = 1
  int hold_events    = 0;         // number of /HOLD conditions entered
  int err_by [0:15];

  // A testbench sets recovery while the controller runs its start-up sequence
  // blindly, without knowing the mode of the part. Frames that are too short,
  // too long or carry an unknown command are then counted, not reported.
  bit recovery      = 1'b0;
  // The sheets do not say whether a one-byte command still executes when more
  // clocks follow it. 0: it does not (the worse case for a recovery sequence).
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

  // ------------------------------------------------------------------ storage
  // "mem" can be filled with $readmemh or by assignment in both simulators. In
  // Icarus that reaches the first MEM_BYTES; poke() and load_bin() reach all
  // addresses in both. No loop ever runs over the whole array.
  localparam int unsigned AMASK = BYTES - 1;

`ifdef __ICARUS__
  logic [7:0]  mem  [0:MEM_BYTES-1];
  logic [7:0]  pool [0:POOL_PAGES*4096-1];
  int unsigned page_slot [0:4095];       // 0: no storage yet, n: slot n-1 of the pool
  int unsigned slots_used = 0;
`else
  logic [7:0]  mem [int unsigned];
`endif

  task poke(input int unsigned a_in, input logic [7:0] d);
    int unsigned a;
    a = a_in & AMASK;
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

  // A byte that was never written reads FFh, the erased state ([M] 8.2.15, [D] 8.2.18).
  function logic [7:0] peek(input int unsigned a_in);
    int unsigned a;
    a = a_in & AMASK;
`ifdef __ICARUS__
    if (a < MEM_BYTES)                peek = mem[a];
    else if (page_slot[a >> 12] == 0) peek = 8'hff;
    else                              peek = pool[(page_slot[a >> 12] - 1) * 4096 + (a & 4095)];
    if ((^peek) === 1'bx)             peek = 8'hff;
`else
    if (mem.exists(a) != 0) peek = mem[a];
    else                    peek = 8'hff;
`endif
  endfunction

  // Loads a binary file at any address of the 24-bit range.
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
  localparam logic [1:0] CRM_NONE = 2'd0, CRM_EB = 2'd1, CRM_BB = 2'd2;

  bit         qpi        = 1'b0;
  logic [1:0] crm        = CRM_NONE;     // continuous-read mode, set by M5-4
  bit         rsten      = 1'b0;         // 66h was the previous instruction
  bit         pd         = 1'b0;         // power-down
  bit         wel        = 1'b0;         // write enable latch
  bit         vwel       = 1'b0;         // 50h was given: next status write is volatile
  bit         wrap_on    = 1'b0;         // inverse of W4
  logic [1:0] wrap_len   = 2'd0;         // W6-5 or P1-0
  logic [1:0] rp_dummy   = 2'd0;         // P5-4
  bit         rp_valid   = 1'b1;         // dummy count set since QPI was entered
  // Status registers: working copy, and the non-volatile copy restored by a reset.
  // DRV1-0 = 11 is the factory default in both sheets. Reserved bits read 0 here.
  logic [7:0] sr1 = 8'h00, nv1 = 8'h00;
  logic [7:0] sr2 = QE_FIXED ? 8'h02 : {6'd0, QE_INIT, 1'b0};
  logic [7:0] nv2 = QE_FIXED ? 8'h02 : {6'd0, QE_INIT, 1'b0};
  logic [7:0] sr3 = 8'h60, nv3 = 8'h60;
  bit         pend = 1'b0;               // status write in progress
  logic [7:0] pend1 = 8'h00, pend2 = 8'h00, pend3 = 8'h00;
  real        t_busy_end = -1.0e9;
  real        t_ready    = 0.0;          // no instruction before this time
  real        t_wr_ok    = 0.0;          // no write instruction before this time

  wire qe = sr2[1];

  // ------------------------------------------------------------- frame state
  localparam logic [2:0] P_CMD = 3'd0, P_ADDR = 3'd1, P_MODE = 3'd2, P_DUMMY = 3'd3,
                         P_DOUT = 3'd4, P_DIN = 3'd5, P_DONE = 3'd6, P_IGN = 3'd7;
  localparam logic [2:0] S_MEM = 3'd0, S_SR1 = 3'd1, S_SR2 = 3'd2, S_SR3 = 3'd3,
                         S_JEDEC = 3'd4, S_DEVID = 3'd5;

  bit          sel      = 1'b0;     // selected, as seen by the model
  logic [2:0]  phase    = P_CMD;
  logic [2:0]  after_dummy = P_DOUT;
  int          width    = 1;        // lines used by the present input phase
  int          d_w      = 1;        // lines used by the data phase
  int          m_w      = 0;        // lines used by the mode byte, 0: none
  int          n_dum    = 0;        // dummy clocks after address and mode byte
  int          bitcnt   = 0;
  int          nclk     = 0;        // rising edges in this frame
  int          extra    = 0;        // clocks after a complete one-byte command
  int          din_bits = 0;
  int          dout_bits = 0;       // output bits the controller had a rising edge for
  logic [23:0] sh       = '0;
  logic [7:0]  cmd      = 8'h00;
  logic [23:0] raddr    = '0;
  bit          addr_x   = 1'b0;
  bit          crm_frame = 1'b0;    // this frame started without an instruction byte
  bit          do_wrap  = 1'b0;
  logic [2:0]  src      = S_MEM;
  int          src_idx  = 0;
  int          out_left = 0;
  logic [7:0]  out_sh   = 8'h00;
  bit          launched = 1'b0;
  bit          was_write = 1'b0;    // the previous frame wrote a status register
  real         lim      = T_CLK_FR;
  bit          rep_clk = 1'b0, rep_su = 1'b0, rep_hd = 1'b0, rep_xz = 1'b0, rep_bus = 1'b0;
  bit          wp_low_seen = 1'b0;

  real t_rise = -1.0e9, t_fall = -1.0e9;          // last SCK edges
  real t_cs_fall = -1.0e9, t_cs_rise = -1.0e9;
  real t_frise = 0.0;                             // last SCK rise of this frame
  real min_per = 1.0e9, min_hi = 1.0e9, min_lo = 1.0e9;
  real t_chg  [0:3];                              // last change of each line
  real t_samp [0:3];                              // last edge that sampled each line
  real t_wp_rise = -1.0e9, t_wrsr_end = -1.0e9;
  bit  wrsr_prot = 1'b0;                          // the last status write needed /WP high
  real t_hold_fall = -1.0e9, t_hold_rise = -1.0e9;
  bit  hold = 1'b0;                               // hold condition
  bit  chk_hl = 1'b0, chk_hh = 1'b0;
  real t_rpin_fall = -1.0e9;
  bit  rpin_low = 1'b0;

  // ------------------------------------------------------------------ outputs
  logic [3:0] o_val  = 4'h0;
  logic [3:0] o_en   = 4'h0;
  localparam real T_FILTER = 0.1;   // checks look this much after an event, in ns
  bit         dead   = 1'b1;        // chip select is high: levels are no longer defined
  bit         hold_z = 1'b0;
  bit         turn_chk = 1'b0, conf_chk = 1'b0, pin_chk = 1'b0;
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

  wire [3:0] drv_en  = hold_z ? 4'h0 : o_en;
  wire [3:0] drv_val = dead ? undef(o_val) : o_val;
  assign sd[0] = drv_en[0] ? drv_val[0] : 1'bz;
  assign sd[1] = drv_en[1] ? drv_val[1] : 1'bz;
  assign sd[2] = drv_en[2] ? drv_val[2] : 1'bz;
  assign sd[3] = drv_en[3] ? drv_val[3] : 1'bz;

  function bit is_xz(input logic v);
    is_xz = (v !== 1'b0) && (v !== 1'b1);     // always 0 in Verilator
  endfunction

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
  // /CS rises the level is undefined for up to tSHQZ, there the X on the line has to
  // show the conflict.
  wire [3:0] conflict;
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_line
      assign conflict[g] = drv_en[g] && !dead && !is_xz(drv_val[g]) && (sd[g] !== drv_val[g]);
      always @(posedge sd[g] or negedge sd[g]) line_changed(g);
    end
  endgenerate

  // The exit frames that [D] 8.2.11 and 8.2.13 recommend end with M7-M0. Without
  // further dummy clocks the falling edge after the last clock already launches data
  // against the controller. During recovery this is a warning, because the sheet
  // itself asks for the frame. Raising /CS while CLK is still high avoids it.
  task bus_error(input string msg);
    if (recovery && crm_frame) warn(msg);
    else                       err(E_BUS, msg);
  endtask

  // Zero-width glitches while the net settles are filtered by a short delay.
  always @(posedge conflict[0] or posedge conflict[1] or posedge conflict[2] or posedge conflict[3])
    conf_chk <= #(T_FILTER) ~conf_chk;
  always @(posedge conf_chk or negedge conf_chk)
    if (conflict != 4'h0 && !rep_bus) begin
      rep_bus = 1'b1;
      bus_error("a line is driven against the memory output");
    end

  // [M] and [D] 8.2.9 to 8.2.13: the lines must be high-impedance before the falling
  // edge that launches the first data. Checked just after that edge, before the
  // model itself turns its drivers on.
  always @(posedge turn_chk or negedge turn_chk)
    for (int i = 0; i < 4; i = i + 1)
      if (turn_lanes[i] && ext_driven(i) && !rep_bus) begin
        rep_bus = 1'b1;
        bus_error("the controller still drives a line when the data phase starts");
      end

  // ------------------------------------------------------------------- inputs
  task line_changed(input int i);
    if (sel && !hold && !rep_hd && ($realtime - t_samp[i] < T_CHDX - EPS)) begin
      rep_hd = 1'b1;
      err(E_HOLD, "data changed less than tCHDX after the sampling edge");
    end
    t_chg[i] = $realtime;
    if (i == 3) hold_pin_changed();
    if (i == 2) wp_pin_changed();
  endtask

  // /WP is only looked at for a status write while SRP = 1 (AC table, note 3).
  task wp_pin_changed;
    if (sd[2] === 1'b1) t_wp_rise = $realtime;
    else begin
      if (sel && cs_n === 1'b0) wp_low_seen = 1'b1;
      if (wrsr_prot && !sel && ($realtime - t_wrsr_end < T_SHWL - EPS)) begin
        wrsr_prot = 1'b0;
        err(E_PINS, "/WP fell or was released less than tSHWL after a status register write");
      end
    end
  endtask

  // [D] 6.1.6: /HOLD acts while CLK is low, otherwise after the next falling edge.
  // [D] 6.1.7: with HOLD/RST = 1 the same pin is /RESET.
  task hold_pin_changed;
    if (!qe) begin
      if (sr3[7]) begin
        if (sd[3] === 1'b0) begin
          rpin_low    = 1'b1;
          t_rpin_fall = $realtime;
          phase       = P_IGN;
        end else if (rpin_low) begin
          rpin_low = 1'b0;
          if ($realtime - t_rpin_fall >= T_RESET - EPS) begin
            do_reset();
            phase = P_IGN;
          end else warn("/RESET pulse shorter than tRESET, no reset modelled");
        end
      // cs_n itself: a controller may release the lines in the instant /CS rises, and
      // this process may run before the one that handles /CS.
      end else if (sel && cs_n === 1'b0) begin
        if (sd[3] === 1'b0) begin
          t_hold_fall = $realtime;
          chk_hl      = 1'b1;
          if ($realtime - t_rise < T_CHHL - EPS) err(E_PINS, "/HOLD fell less than tCHHL after CLK rise");
        end else begin
          t_hold_rise = $realtime;
          chk_hh      = 1'b1;
          if ($realtime - t_rise < T_CHHH - EPS) err(E_PINS, "/HOLD rose less than tCHHH after CLK rise");
        end
        if (sck === 1'b0) hold_update();
      end
    end
  endtask

  task hold_update;
    bit want;
    want = sel && !qe && !sr3[7] && (sd[3] === 1'b0);
    if (want && !hold) begin
      hold        = 1'b1;
      hold_events = hold_events + 1;
      hold_z     <= #(T_HLQZ) 1'b1;
    end else if (!want && hold) begin
      hold    = 1'b0;
      hold_z <= #(T_HHQX) 1'b0;
    end
  endtask

  // Samples w lines into sh. care = 0: an unknown level is accepted here.
  // timed = 0: the sheet calls the bits "don't care", no set-up and hold either.
  task take(input int w, input bit care, input bit timed);
    for (int i = 0; i < w; i = i + 1) begin
      if (timed && (care || !is_xz(sd[i]))) begin
        if (is_xz(sd[i]) && !rep_xz) begin
          rep_xz = 1'b1;
          // An SPI frame leaves IO1 floating, and a part left in QPI mode samples it.
          // No controller can avoid that, so recovery covers the instruction byte.
          if (phase == P_CMD) refuse(E_XZ, "unknown or floating level in the instruction");
          else                err(E_XZ, "unknown or floating level at the sampling edge");
        end
        if (($realtime - t_chg[i] < T_DVCH - EPS) && !rep_su) begin
          rep_su = 1'b1;
          err(E_SETUP, "data changed less than tDVCH before the sampling edge");
        end
        t_samp[i] = $realtime;
      end
    end
    case (w)
      1:       sh = {sh[22:0], sd[0]};
      2:       sh = {sh[21:0], sd[1:0]};
      default: sh = {sh[19:0], sd};
    endcase
    bitcnt = bitcnt + w;
  endtask

  // ------------------------------------------------------------------ helpers
  function bit is_busy();
    is_busy = ($realtime < t_busy_end - EPS);
  endfunction

  // Completes a status register write whose time tW has passed.
  task settle;
    if (pend && !is_busy()) begin
      pend = 1'b0;
      nv1 = pend1;  nv2 = pend2;  nv3 = pend3;
      sr1 = pend1;  sr2 = pend2;  sr3 = pend3;
      wel = 1'b0;                              // 8.2.5: cleared when the cycle ends
    end
  endtask

  // [M] page 59, [D] 8.2.45: back to the power-on state, volatile settings are lost.
  task do_reset;
    if (is_busy()) err(E_STATE, "reset during a status register write, contents may be corrupted");
    pend = 1'b0;  t_busy_end = -1.0e9;
    sr1 = nv1;  sr2 = nv2;  sr3 = nv3;
    qpi = 1'b0;  crm = CRM_NONE;  rsten = 1'b0;  pd = 1'b0;  wel = 1'b0;  vwel = 1'b0;
    wrap_on = 1'b0;  wrap_len = 2'd0;  rp_dummy = 2'd0;  rp_valid = 1'b1;
    t_ready = $realtime + T_RST;
  endtask

  // Next array address. Wrapped reads stay inside their 8/16/32/64-byte section.
  function logic [23:0] bump(input logic [23:0] a);
    logic [23:0] n;
    n = a + 24'd1;
    if (do_wrap)
      case (wrap_len)
        2'd0:    bump = {a[23:3], n[2:0]};
        2'd1:    bump = {a[23:4], n[3:0]};
        2'd2:    bump = {a[23:5], n[4:0]};
        default: bump = {a[23:6], n[5:0]};
      endcase
    else bump = n & AMASK[23:0];
  endfunction

  task next_byte(output logic [7:0] b);
    case (src)
      S_MEM: begin
        b     = addr_x ? {2{undef(4'h0)}} : peek({8'd0, raddr});
        raddr = bump(raddr);
      end
      S_SR1: begin settle(); b = {sr1[7:2], wel, is_busy()}; end
      S_SR2: begin settle(); b = sr2; end
      S_SR3: begin settle(); b = sr3; end
      S_JEDEC:                                       // [M] 8.1.1: EF 40 18, [D] 8.1.1: EF 70 18
        case (src_idx)
          0:       b = 8'hef;
          1:       b = QE_FIXED ? 8'h40 : 8'h70;
          2:       b = 8'h18;
          default: b = {2{undef(4'h0)}};             // the sheets show three bytes only
        endcase
      default: b = 8'h17;                            // device ID of ABh, 8.1.1
    endcase
    src_idx = src_idx + 1;
  endtask

  // ----------------------------------------------------------------- commands
  // Prepares a read with address: lines for address, mode byte and data, and the
  // number of dummy clocks between them.
  task set_read(input int aw, input int mw, input int dum, input int dw);
    phase = P_ADDR;  width = aw;  m_w = mw;  n_dum = dum;  d_w = dw;
    after_dummy = P_DOUT;  src = S_MEM;  do_wrap = 1'b0;
  endtask

  task set_out(input logic [2:0] s, input int w);
    phase = P_DOUT;  src = s;  d_w = w;
  endtask

  task need_qe(input string name);
    if (!qe) begin
      phase = P_IGN;
      refuse(E_STATE, {name, " while QE = 0, ignored by the part"});
    end
  endtask

  task decode(input logic [7:0] c);
    cmd    = c;
    lim    = T_CLK_FR;
    bitcnt = 0;
    if (c != 8'h99) rsten = 1'b0;                    // any other instruction cancels 66h
    if ((^c) === 1'bx) phase = P_IGN;                // already reported by take()
    else if (pd && c != 8'hab) begin                 // 8.2.24: only ABh is recognised
      phase = P_IGN;
      refuse(E_STATE, $sformatf("command %02x in power-down, only ABh is recognised", c));
    end else if (is_busy() && c != 8'h05 && c != 8'h35 && c != 8'h15 && c != 8'h66 && c != 8'h99) begin
      phase = P_IGN;
      refuse(E_STATE, $sformatf("command %02x while BUSY = 1", c));
    end else if (qpi) decode_qpi(c);
    else              decode_spi(c);
  endtask

  task decode_spi(input logic [7:0] c);
    case (c)
      8'h03: begin set_read(1, 0, 0, 1); lim = T_CLK_03; end     // 8.2.6
      8'h0b: set_read(1, 0, 8, 1);                               // 8.2.7
      8'h3b: set_read(1, 0, 8, 2);                               // fast read dual output
      8'h6b: begin set_read(1, 0, 8, 4); need_qe("6Bh"); end     // fast read quad output
      8'hbb: set_read(2, 2, 0, 2);                               // fast read dual I/O
      8'heb: begin                                               // fast read quad I/O
        set_read(4, 4, 4, 4);
        do_wrap = wrap_on;
        need_qe("EBh");
      end
      8'h77: begin                                               // set burst with wrap
        phase = P_DUMMY; n_dum = 6; after_dummy = P_DIN; d_w = 4;
        need_qe("77h");
      end
      8'h05: set_out(S_SR1, 1);
      8'h35: set_out(S_SR2, 1);
      8'h15: set_out(S_SR3, 1);
      8'h9f: set_out(S_JEDEC, 1);
      8'hab: begin phase = P_DUMMY; n_dum = 24; after_dummy = P_DOUT; src = S_DEVID; d_w = 1; end
      8'h01, 8'h31, 8'h11: begin phase = P_DIN; d_w = 1; end
      8'h06, 8'h04, 8'h50, 8'hb9, 8'h66, 8'h99: phase = P_DONE;
      8'hff: phase = P_DONE;     // no such SPI instruction, but harmless: see do_command
      8'h38: if (HAS_QPI) phase = P_DONE;
             else begin phase = P_IGN; refuse(E_CMD, "command 38h does not exist in this variant"); end
      8'h02, 8'h32, 8'h20, 8'h52, 8'hd8, 8'hc7, 8'h60, 8'h75, 8'h7a, 8'h90, 8'h92, 8'h94,
      8'h4b, 8'h5a, 8'h44, 8'h42, 8'h48, 8'h36, 8'h39, 8'h3d, 8'h7e, 8'h98: begin
        phase = P_IGN;
        err(E_CMD, $sformatf("command %02x exists in the part but is NOT MODELLED", c));
      end
      8'h0d, 8'hbd, 8'hed: begin
        phase = P_IGN;
        if (!QE_FIXED) err(E_CMD, $sformatf("DTR command %02x exists in the part but is NOT MODELLED", c));
        else           refuse(E_CMD, $sformatf("command %02x does not exist in this variant", c));
      end
      8'hc0, 8'h0c, 8'h0e: begin
        phase = P_IGN;
        if (HAS_QPI) refuse(E_STATE, $sformatf("command %02x is accepted in QPI mode only", c));
        else         refuse(E_CMD, $sformatf("command %02x does not exist in this variant", c));
      end
      default: begin phase = P_IGN; refuse(E_CMD, $sformatf("command %02x does not exist", c)); end
    endcase
  endtask

  // [D] 8.1.4. In QPI mode every byte takes two clocks on four lines. The dummy
  // count of 0Bh, 0Ch and EBh comes from P5-4; for EBh the first two dummy clocks
  // carry M7-M0 ([D] 8.2.13, figure 24c).
  task qpi_read(input bit mode_byte);
    int n;
    n = 2 + 2 * int'(rp_dummy);
    if (mode_byte) set_read(4, 4, n - 2, 4);
    else           set_read(4, 0, n, 4);
    case (rp_dummy)
      2'd0:    lim = T_CLK_Q2;
      2'd1:    lim = T_CLK_Q4;
      2'd2:    lim = T_CLK_Q6;
      default: lim = T_CLK_Q8;
    endcase
    if (!rp_valid) begin
      warn("QPI read, but C0h was not given since QPI mode was entered ([D] 8.2.35)");
      rp_valid = 1'b1;
    end
  endtask

  task decode_qpi(input logic [7:0] c);
    case (c)
      8'h0b: qpi_read(1'b0);
      8'heb: qpi_read(1'b1);
      8'h0c: begin qpi_read(1'b0); do_wrap = 1'b1; end
      8'h05: set_out(S_SR1, 4);
      8'h35: set_out(S_SR2, 4);
      8'h15: set_out(S_SR3, 4);
      8'h9f: set_out(S_JEDEC, 4);
      8'hab: begin phase = P_DUMMY; n_dum = 6; after_dummy = P_DOUT; src = S_DEVID; d_w = 4; end
      8'h01, 8'h31, 8'h11, 8'hc0: begin phase = P_DIN; d_w = 4; end
      8'h06, 8'h04, 8'h50, 8'hb9, 8'h66, 8'h99, 8'hff: phase = P_DONE;
      8'h02, 8'h20, 8'h52, 8'hd8, 8'hc7, 8'h60, 8'h75, 8'h7a, 8'h90, 8'h7e, 8'h98, 8'h3d,
      8'h36, 8'h39, 8'h0d, 8'h0e, 8'hed: begin
        phase = P_IGN;
        err(E_CMD, $sformatf("command %02x exists in QPI mode but is NOT MODELLED", c));
      end
      8'h03, 8'h3b, 8'h6b, 8'hbb, 8'h77, 8'h38, 8'h32, 8'h92, 8'h94, 8'h4b, 8'h5a, 8'h44, 8'h42,
      8'h48, 8'hbd: begin
        phase = P_IGN;
        refuse(E_STATE, $sformatf("command %02x is not available in QPI mode", c));
      end
      default: begin phase = P_IGN; refuse(E_CMD, $sformatf("command %02x does not exist", c)); end
    endcase
  endtask

  task enter_dummy_or_data;
    if (n_dum == 0) phase = after_dummy;
    else            phase = P_DUMMY;
    if (addr_x && !rep_xz) begin
      rep_xz = 1'b1;
      err(E_XZ, "unknown level in the address");
    end
    // [M] 9.6 note 6, [D] 9.6 note 6 and 8.2.35: the sheet gives its numbers for quad
    // reads that start on a multiple of four. No rule forbids others, hence a warning.
    if (src == S_MEM && after_dummy == P_DOUT && d_w == 4 && !addr_x && raddr[1:0] != 2'd0)
      warn("quad read from an address that is not a multiple of four");
  endtask

  // M7-M0 is complete. Continuous read needs M5-4 = 10.
  task mode_byte(input logic [7:0] m);
    if (HAS_CRM) begin
      if (m[4] === 1'b1 || m[5] === 1'b0) crm = CRM_NONE;
      else begin
        // Outside a continuous-read frame take() has reported the bit already.
        if ((^m[5:4]) === 1'bx && !rep_xz) err(E_XZ, "M5-4 unknown, the part may stay in continuous read");
        crm = (cmd == 8'hbb) ? CRM_BB : CRM_EB;
      end
    end
    // [M] 8.2.10, 8.2.11 and table 8.1.3 note 11: M7-M0 should be Fxh.
    // Not in a frame that starts inside continuous read: the exit frame drives IO0 only.
    if (QE_FIXED && !crm_frame && m[7:4] !== 4'hf) err(E_MODE, "M7-M4 is not Fh, the data sheet of this variant asks for Fxh");
  endtask

  // ---------------------------------------------------------- one-byte commands
  task do_command;
    bit run;
    run = 1'b1;
    if (extra != 0) begin
      refuse(E_LONG, $sformatf("%0d clocks after the complete command %02x", extra, cmd));
      run = exec_overlong && (cmd != 8'hb9);         // B9h: 8.2.24 says not executed
    end
    if (run)
      case (cmd)
        8'h66: rsten = 1'b1;
        8'h99:
          if (rsten) do_reset();
          else refuse(E_STATE, "99h without 66h directly before it, no reset");
        8'hff:
          // In SPI mode no table lists FFh; [D] 8.2.13 recommends it to end the
          // continuous-read mode, so it must be harmless when that mode is off.
          if (qpi) qpi = 1'b0;
        8'h38:
          if (qe) begin qpi = 1'b1; rp_valid = 1'b0; end
          else refuse(E_STATE, "38h while QE = 0, ignored by the part");
        8'hb9: begin pd = 1'b1; t_ready = $realtime + T_DP; end
        8'h04: begin wel = 1'b0; end
        8'h06, 8'h50:
          if ($realtime < t_wr_ok - EPS) err(E_EARLY, "write enable before tPUW is over, ignored");
          else if (cmd == 8'h06) wel  = 1'b1;
          else                   vwel = 1'b1;
        default: ;
      endcase
    if (cmd == 8'h99) rsten = 1'b0;
  endtask

  // 8.2.5: status register writes. din_bits counts the data bits received.
  task do_write_sr;
    logic [7:0] b1, b2, b3, d;
    bit ok;
    d  = sh[7:0];
    b1 = sr1; b2 = sr2; b3 = sr3;
    ok = 1'b1;
    if (din_bits != 8 && !(cmd == 8'h01 && din_bits == 16)) begin
      refuse(E_CUT, "status register write does not end on its byte boundary, ignored");
      ok = 1'b0;
    end else if ($realtime < t_wr_ok - EPS) begin
      err(E_EARLY, "status register write before tPUW is over, ignored");
      ok = 1'b0;
    end else if (!wel && !vwel) begin
      err(E_STATE, "status register write without 06h or 50h, ignored");
      ok = 1'b0;
    end else if (sr2[0]) begin
      err(E_STATE, "status register write while SRL = 1, ignored");
      ok = 1'b0;
    end else if (sr1[7] && !qe && wp_low_seen) begin
      err(E_STATE, "status register write with SRP = 1 and /WP low, ignored");
      ok = 1'b0;
    end
    if (ok) begin
      if (cmd == 8'h01) begin
        if (din_bits == 16) begin b1 = {sh[15:10], 2'b00}; b2 = d; end
        else b1 = {d[7:2], 2'b00};
      end
      else if (cmd == 8'h31) b2 = d;
      else                   b3 = {d[7:5], 2'b00, d[2], 2'b00};
      b2[7] = sr2[7];                                // SUS is read-only
      b2[2] = 1'b0;                                  // reserved
      b2[5:3] = b2[5:3] | nv2[5:3];                  // LB3-1 are one-time programmable
      if (QE_FIXED) b2[1] = 1'b1;                    // [M] 7.1.4: fixed for IQ
      if (qpi)      b2[1] = 1'b1;                    // [D] 8.2.5: not writable in QPI mode
      wrsr_prot = sr1[7] && !qe;
      if (wrsr_prot && (t_cs_fall - t_wp_rise < T_WHSL - EPS))
        err(E_PINS, "/WP rose less than tWHSL before /CS fell");
      if (wel) begin
        pend = 1'b1; pend1 = b1; pend2 = b2; pend3 = b3;
        t_busy_end = $realtime + T_W;
      end else begin
        sr1 = b1; sr2 = b2; sr3 = b3;
      end
      vwel       = 1'b0;
      t_wrsr_end = $realtime;
      was_write  = 1'b1;
    end
  endtask

  // --------------------------------------------------------------- chip select
  task cs_fall;
    settle();
    if ($realtime - t_cs_rise < (was_write ? T_SHSL2 : T_SHSL1) - EPS)
      err(E_CSHIGH, was_write ? "/CS high shorter than tSHSL2" : "/CS high shorter than tSHSL1");
    if ($realtime - t_rise < T_CHSL - EPS) err(E_CSHOLD, "/CS fell less than tCHSL after CLK rise");
    t_cs_fall = $realtime;
    sel = 1'b1;  dead = 1'b0;  was_write = 1'b0;
    nclk = 0;  bitcnt = 0;  extra = 0;  din_bits = 0;  dout_bits = 0;  src_idx = 0;  out_left = 0;
    launched = 1'b0;  addr_x = 1'b0;  crm_frame = 1'b0;  sh = '0;  lim = T_CLK_FR;
    rep_clk = 1'b0; rep_su = 1'b0; rep_hd = 1'b0; rep_xz = 1'b0; rep_bus = 1'b0;
    min_per = 1.0e9;  min_hi = 1.0e9;  min_lo = 1.0e9;
    chk_hl = 1'b0;  chk_hh = 1'b0;
    wp_low_seen = 1'b0;
    for (int i = 0; i < 4; i = i + 1) t_samp[i] = -1.0e9;
    if ($realtime < t_ready - EPS) begin
      phase = P_IGN;
      err(E_EARLY, "/CS low before the part is ready (tVSL, tRST, tDP or tRES)");
    end else if (rpin_low) phase = P_IGN;
    else if (crm != CRM_NONE) begin
      // The previous read set M5-4 = 10: the address follows without an instruction.
      crm_frame = 1'b1;
      if (qpi) qpi_read(1'b1);
      else if (crm == CRM_EB) begin set_read(4, 4, 4, 4); do_wrap = wrap_on; end
      else set_read(2, 2, 0, 2);
      cmd   = (crm == CRM_BB) ? 8'hbb : 8'heb;
      rsten = 1'b0;
    end else begin
      phase = P_CMD;
      width = qpi ? 4 : 1;
    end
    hold = 1'b0;
    pin_chk <= #(T_FILTER) ~pin_chk;
  endtask

  // The levels of /HOLD and /WP at the start of a frame. A controller may drive them
  // in the same instant in which /CS falls, so they are read a moment later.
  always @(posedge pin_chk or negedge pin_chk)
    if (sel) begin
      if (sd[2] !== 1'b1) wp_low_seen = 1'b1;
      if (sck === 1'b0)   hold_update();
    end

  task cs_rise;
    t_cs_rise = $realtime;
    sel  = 1'b0;
    dead = 1'b1;
    o_en <= #(T_SHQZ) 4'h0;
    if (hold) warn("/CS rose during a /HOLD condition ([D] 6.1.6 asks for /CS low)");
    // Later than a pending "hold_z <= 1", which would otherwise stay for good.
    if (hold || hold_z) hold_z <= #(T_HLQZ + T_FILTER) 1'b0;
    hold = 1'b0;
    if (nclk > 0) begin
      if ($realtime - t_rise < T_CHSH - EPS) err(E_CSHOLD, "/CS rose less than tCHSH after CLK rise");
      if (phase == P_CMD) check_clock();
      case (phase)
        P_CMD: begin
          // Less than eight bits are no instruction. The sheets do not discuss it.
          rsten = 1'b0;
          refuse(E_CUT, $sformatf("/CS rose after %0d clocks, inside the instruction byte", nclk));
        end
        P_ADDR: refuse(E_CUT, "/CS rose inside the address");
        P_MODE: refuse(E_CUT, "/CS rose inside the mode byte");
        P_DUMMY:
          if (cmd == 8'hab) leave_pd(T_RES1);
          else if (cmd == 8'h77) refuse(E_CUT, "77h without its wrap bits, ignored");
          // A frame that ends with the mode byte is the recommended way out of
          // continuous read ([D] 8.2.13). Ending inside the dummy clocks is legal
          // (section 8), but no controller has a reason to do it.
          else if (bitcnt != 0) warn("/CS rose inside the dummy clocks");
        P_DOUT: begin
          if (cmd == 8'hab) leave_pd((dout_bits == 0) ? T_RES1 : T_RES2);
          // Section 8: a read may end after any bit, so this is no violation.
          else if (dout_bits % 8 != 0) warn("/CS rose inside an output byte");
        end
        P_DIN:
          if (cmd == 8'h77) begin
            if (din_bits == 8) begin wrap_on = !sh[4]; wrap_len = sh[6:5]; end
            else refuse(E_CUT, "77h with a wrong number of wrap bits, ignored");
          end else if (cmd == 8'hc0) begin
            if (din_bits == 8) begin rp_dummy = sh[5:4]; wrap_len = sh[1:0]; rp_valid = 1'b1; end
            else refuse(E_CUT, "C0h with a wrong number of parameter bits, ignored");
          end else do_write_sr();
        P_DONE: do_command();
        default: ;
      endcase
    end
  endtask

  task leave_pd(input real t);
    if (pd) begin
      pd      = 1'b0;
      t_ready = $realtime + t;
    end
  endtask

  // --------------------------------------------------------------------- clock
  // The limit belongs to the whole instruction, so it is applied to the fastest
  // clock seen since /CS fell as soon as the instruction is known.
  task check_clock;
    if (!rep_clk && (min_per < lim - EPS || min_hi < CLK_PW * lim - EPS || min_lo < CLK_PW * lim - EPS)) begin
      rep_clk = 1'b1;
      err(E_CLOCK, $sformatf("command %02x: SCK period %0.3f, high %0.3f, low %0.3f ns, minimum period %0.3f ns",
                             cmd, min_per, min_hi, min_lo, lim));
    end
  endtask

  task sck_rise;
    if (!sel) begin
      if ($realtime - t_cs_rise < T_SHCH - EPS) err(E_CSHOLD, "CLK rose less than tSHCH after /CS rise");
    end else begin
      // Checked in the hold condition too: that is where the edge after /HOLD fell lands.
      if (chk_hl && $realtime - t_hold_fall < T_HLCH - EPS) err(E_PINS, "CLK rose less than tHLCH after /HOLD fell");
      if (chk_hh && $realtime - t_hold_rise < T_HHCH - EPS) err(E_PINS, "CLK rose less than tHHCH after /HOLD rose");
      chk_hl = 1'b0;
      chk_hh = 1'b0;
    end
    if (sel && !hold) begin
      if (!qe && !sr3[7] && is_xz(sd[3]) && !rep_xz) begin
        rep_xz = 1'b1;
        err(E_XZ, "IO3 is /HOLD while QE = 0, and it floats");
      end
      if (nclk == 0) begin
        if ($realtime - t_cs_fall < T_SLCH - EPS) err(E_CSSETUP, "CLK rose less than tSLCH after /CS fell");
      end else begin
        if ($realtime - t_frise < min_per) min_per = $realtime - t_frise;
        if ($realtime - t_fall  < min_lo)  min_lo  = $realtime - t_fall;
      end
      nclk    = nclk + 1;
      t_frise = $realtime;
      case (phase)
        P_CMD: begin
          take(width, 1'b1, 1'b1);
          if (bitcnt == 8) decode(sh[7:0]);
        end
        P_ADDR: begin
          // The frame that ends continuous read may use IO0 only ([D] 8.2.13), so an
          // unknown address counts only if the frame goes on past the mode byte.
          if (crm_frame) begin
            take(width, 1'b0, 1'b1);
            for (int i = 0; i < width; i = i + 1) if (is_xz(sd[i])) addr_x = 1'b1;
          end else take(width, 1'b1, 1'b1);
          if (bitcnt == 24) begin
            raddr  = sh & AMASK[23:0];
            if ((^sh) === 1'bx) addr_x = 1'b1;
            bitcnt = 0;
            if (m_w != 0) begin phase = P_MODE; width = m_w; end
            else enter_dummy_or_data();
          end
        end
        P_MODE: begin
          // M3-M0 are "don't care" in both sheets.
          take(width, !crm_frame, bitcnt < 4);
          if (bitcnt == 8) begin
            bitcnt = 0;
            mode_byte(sh[7:0]);
            if (crm_frame) begin
              // Whether the unknown address matters shows at the next clock.
              if (n_dum == 0) phase = after_dummy; else phase = P_DUMMY;
            end else enter_dummy_or_data();
          end
        end
        P_DUMMY: begin
          if (crm_frame && bitcnt == 0) enter_dummy_or_data();
          bitcnt = bitcnt + 1;
          if (bitcnt == n_dum) begin bitcnt = 0; phase = after_dummy; end
        end
        P_DOUT: begin
          if (crm_frame && n_dum == 0 && dout_bits == 0 && addr_x && !rep_xz) begin
            rep_xz = 1'b1;
            err(E_XZ, "unknown level in the address");
          end
          dout_bits = dout_bits + d_w;
        end
        P_DIN: begin
          // W3-W0 of 77h are not used.
          take(d_w, 1'b1, !(cmd == 8'h77 && din_bits >= 4));
          din_bits = din_bits + d_w;
        end
        P_DONE:  extra = extra + 1;
        default: ;
      endcase
      if (phase != P_CMD) check_clock();
    end
    t_rise = $realtime;
  endtask

  task sck_fall;
    if (sel) begin
      if (!hold) begin
        if (nclk > 0 && $realtime - t_frise < min_hi) min_hi = $realtime - t_frise;
        if (phase == P_DOUT) launch();
      end
      hold_update();
    end
    t_fall = $realtime;
  endtask

  // Data leave on the falling edge: the old level holds for tCLQX, the new one is
  // valid after tCLQV, in between the line is undefined (figure 9.7).
  task launch;
    logic [3:0] lanes, v;
    if (out_left == 0) begin
      next_byte(out_sh);
      out_left = 8;
    end
    case (d_w)
      1:       begin lanes = 4'b0010; v = {2'b00, out_sh[7], 1'b0}; end   // DO is IO1
      2:       begin lanes = 4'b0011; v = {2'b00, out_sh[7:6]};     end
      default: begin lanes = 4'b1111; v = out_sh[7:4];              end
    endcase
    out_sh   = out_sh << d_w;
    out_left = out_left - d_w;
    if (!launched) begin
      launched   = 1'b1;
      turn_lanes = lanes;
      turn_chk  <= #(T_FILTER) ~turn_chk;
    end
    o_val <= #(T_CLQX) undef(v);
    o_en  <= #(T_CLQX) lanes;
    o_val <= #(T_CLQV) v;
  endtask

  // One process for both signals, so that the order of simultaneous edges is the
  // same in every simulator: chip select first.
  logic cs_q = 1'b1, sck_q = 1'b0;
  always @(posedge cs_n or negedge cs_n or posedge sck or negedge sck) begin
    if (cs_n !== cs_q) begin
      if ($realtime > 0.0 && is_xz(cs_n)) err(E_XZ, "/CS is unknown or floating");
      if (sel && cs_n !== 1'b0)       cs_rise();
      else if (!sel && cs_n === 1'b0) cs_fall();
      cs_q = cs_n;
    end
    if (sck !== sck_q) begin
      if (sel && is_xz(sck)) err(E_XZ, "CLK is unknown or floating while /CS is low");
      if (sck === 1'b1)                        sck_rise();
      else if (sck === 1'b0 && sck_q === 1'b1) sck_fall();
      sck_q = sck;
    end
  end

  // ------------------------------------------------------------------ start-up
  // Puts the part into one of the states listed at START_STATE, with the factory
  // contents of its registers. A testbench can call it again while /CS is high, for
  // example when only the controller is reset. State 0 is a new power-up.
  task set_state(input int n, input bit wrap);
    int st;
    st = n;
    if (((st == 2 || st == 4) && !HAS_QPI) || ((st == 3 || st == 4 || st == 6) && !HAS_CRM)) begin
      err(E_CONFIG, "this variant does not have the requested start state, SPI mode is used");
      st = 1;
    end
    nv1 = 8'h00;
    nv2 = QE_FIXED ? 8'h02 : {6'd0, QE_INIT, 1'b0};
    nv3 = 8'h60;
    if (st >= 2 && st <= 4) nv2[1] = 1'b1;           // these states need QE = 1
    pend = 1'b0;  t_busy_end = -1.0e9;
    do_reset();
    t_ready = -1.0e9;
    if (st == 0) begin
      t_ready = $realtime + T_VSL;
      t_wr_ok = $realtime + T_PUW;
    end else t_wr_ok = -1.0e9;
    if (st == 2 || st == 4) begin qpi = 1'b1; rp_valid = 1'b0; end
    if (st == 3 || st == 4) crm = CRM_EB;
    if (st == 5)            pd  = 1'b1;
    if (st == 6)            crm = CRM_BB;
    wrap_on = wrap;
  endtask

  int start;
  initial begin
    for (int i = 0; i < 4; i = i + 1) begin t_chg[i] = -1.0e9; t_samp[i] = -1.0e9; end
    start = START_STATE;
    if ($value$plusargs("flash_start=%d", start)) $display("%m: start state %0d from +flash_start", start);
    if ((BYTES & (BYTES - 1)) != 0 || BYTES > 16 * 1024 * 1024 || BYTES < 4096)
      err(E_CONFIG, "BYTES must be a power of two from 4 KiB to 16 MiB");
    set_state(start, START_WRAP || ($test$plusargs("flash_wrap") != 0));
  end
endmodule

/* verilator lint_on BLKSEQ */
/* verilator lint_on PROCASSINIT */
/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on SYNCASYNCNET */
`default_nettype wire
