// tb_tiny_sys: the TINY system on a board (docs/spec.md section 10.2), under Verilator.
//
// rvp_tiny_sys runs a program from the flash model and keeps its data in the RAM model. Every
// instruction is compared with Spike (tb/lockstep.cc), which sees the address map of the system:
// what the reference reads from its flash and RAM has to come back through the serial port. At
// the end the RAM model has to hold what the program stored, byte by byte.
//
// Further checks, independent of the program: the protocol checker on both core interfaces, the
// pin rules of tb/bridge_pin_props.sv, the memory models' own rules (every violation of their
// data sheets counts as a failure), no line driven from two sides, all pins released in reset.
//
// Plusargs:
//   +hex=FILE        program image, $readmemh syntax, 32-bit words at {address[31:2]}. Words in the
//                    RAM region are there from the start; a program without such words has to
//                    copy its data from the flash
//   +tohost=HEX      a store of 1 there ends the run as passed, any other value but 0 as failed. If
//                    it is the GPIO output register (sw/tiny), 0xA5 means passed, 0xC0 + n failed
//   +seed=N          seed of the asynchronous inputs
//   +timeout=N       watchdog in cycles (default 20,000,000)
//   +ns=N            clock period in 0.1 ns (default 400: 25 MHz)
//   +pout=N +pin=N   delay from the chip's flop to the board and back, in 0.1 ns (default 40)
//   +late            hold the read-sample option at 1
//   +single          the flash has its quad-enable bit clear (IM part only)
//   +flash_start=N +psram_start=N   the state the memories are found in, see the models
//   +irqrand         raise the external interrupt at random. The program answers it by raising
//                    GPIO output 6
//   +rerun=N         run for N cycles, pull the reset at some point within a cycle, whatever the
//                    memories are doing, load the program again and only then start to compare
//   +noload=N        corrupts bit 0 of byte N of the flash model (checks the checkers)

module tb_tiny_sys;
  timeunit 1ns;
  timeprecision 1ps;

  parameter int unsigned FETCH_DEPTH    = 1;
  parameter bit          RF_RESET       = 1'b1;
  parameter int unsigned STARTUP_CYCLES = 80;         // 0: the 150 us of the product
  parameter bit          FLASH_IQ       = 1'b0;       // the part with a fixed quad-enable bit

  localparam logic [7:0] FLASH_TOP = 8'h00;
  localparam logic [8:0] RAM_TOP   = 9'b0000_0001_0;
  localparam logic [31:0] GPIO_OUT = 32'h0300_0000;
  localparam logic [31:0] GPIO_IN  = 32'h0300_0004;

  // --- Options ----------------------------------------------------------------------------------
  string       hexfile;
  logic [31:0] tohost;
  int          seed = 1, timeout = 20_000_000, tenths = 400, pout = 40, pin = 40, spoil = -1;
  bit          irq_random, single;
  real         half, d_out, d_in;

  // --- Clock and reset --------------------------------------------------------------------------
  logic clk = 1'b0;
  logic rst_pad_n = 1'b1;
  wire  rst_n;
  int   cycle = 0;

  initial begin
    void'($value$plusargs("ns=%d", tenths));
    void'($value$plusargs("pout=%d", pout));
    void'($value$plusargs("pin=%d", pin));
    half  = tenths / 20.0;
    d_out = pout / 10.0;
    d_in  = pin / 10.0;
    forever #(half) clk = !clk;
  end

  // Registers hold random values until the first clock edge in reset: in a simulation a flop takes
  // its asynchronous reset at an edge, and there is none if the reset synchroniser powers up at 0.
  bit powered = 1'b0;
  int rerun = 0;
  bit comparing = 1'b0;                                // the run that counts has started
  initial begin
    void'($value$plusargs("rerun=%d", rerun));
    #1 rst_pad_n = 1'b0;
    #(half * 4);
    powered = 1'b1;
    if (rerun == 0) load_program();
    #(half * 4 + 3.0);
    comparing = (rerun == 0);
    rst_pad_n = 1'b1;
    if (rerun != 0) begin
      load_program();
      wait (cycle == rerun);
      #((rerun % 23) * half / 12.0) rst_pad_n = 1'b0;
      #(half * 6);
      load_program();
      comparing = 1'b1;
      #(half * 2 + 3.0) rst_pad_n = 1'b1;
    end
  end

  always @(posedge clk) cycle <= rst_n ? cycle + 1 : 0;

  bit failed = 1'b0;
  task automatic fail(input string msg);
    if (!failed) $display("TB ERROR cycle %0d: %s", cycle, msg);
    failed = 1'b1;
  endtask

  // --- Device under test ------------------------------------------------------------------------
  wire  [7:0] uo_out, uio_out, uio_oe;
  logic [7:0] uio_in;
  logic [7:0] ui_in;

  rvp_tiny_sys #(
    .FETCH_DEPTH   (FETCH_DEPTH),
    .RF_RESET      (32'(RF_RESET)),
    .STARTUP_CYCLES(STARTUP_CYCLES)
  ) dut (
    .clk_i      (clk),
    .rst_ni     (rst_pad_n),
    .rst_sync_no(rst_n),
    .ui_in_i    (ui_in),
    .uo_out_o   (uo_out),
    .uio_in_i   (uio_in),
    .uio_out_o  (uio_out),
    .uio_oe_o   (uio_oe)
  );

  // --- Board: delays, pull-ups on the chip selects, the flash and the two RAMs --------------------
  logic [7:0] pad_o = 8'h00, pad_oe = 8'h00;
  always @(uio_out) pad_o  <= #(d_out) uio_out;
  always @(uio_oe or powered) pad_oe <= #(d_out) powered ? uio_oe : 8'h00;

  wire cs0_n = pad_oe[0] ? pad_o[0] : 1'b1;
  wire cs1_n = pad_oe[6] ? pad_o[6] : 1'b1;
  wire cs2_n = pad_oe[7] ? pad_o[7] : 1'b1;
  wire sck   = pad_oe[3] ? pad_o[3] : 1'b0;
  wire [3:0] sd;
  wire [3:0] our_o  = {pad_o[5], pad_o[4], pad_o[2], pad_o[1]};
  wire [3:0] our_oe = {pad_oe[5], pad_oe[4], pad_oe[2], pad_oe[1]};
  assign sd[0] = our_oe[0] ? our_o[0] : 1'bz;
  assign sd[1] = our_oe[1] ? our_o[1] : 1'bz;
  assign sd[2] = our_oe[2] ? our_o[2] : 1'bz;
  assign sd[3] = our_oe[3] ? our_o[3] : 1'bz;

  spi_flash_model #(.QE_FIXED(FLASH_IQ), .START_STATE(1)) u_flash (.cs_n(cs0_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(1)) u_ram_a (.cs_n(cs1_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(1)) u_ram_b (.cs_n(cs2_n), .sck(sck), .sd(sd));

  wire [7:0] board = {cs2_n, cs1_n, sd[3], sd[2], sck, sd[1], sd[0], cs0_n};
  always @(board) uio_in <= #(d_in) board;

  // The models know who drives a line. Seen from here: two enables on one line are an error.
  always @(posedge clk) if (powered) begin
    if ((our_oe & (u_flash.o_en | u_ram_a.o_en | u_ram_b.o_en)) != 4'd0 ||
        (u_flash.o_en & (u_ram_a.o_en | u_ram_b.o_en)) != 4'd0 || (u_ram_a.o_en & u_ram_b.o_en) != 4'd0)
      fail("a data line is driven from two sides");
  end

  // The first frames after reset are sent without knowing in which mode the memories are. The
  // chip select of a frame rises some time after the bridge has counted it.
  logic [3:0] op_1 = 4'd0, op_2 = 4'd0, op_3 = 4'd0;
  always @(posedge clk or negedge rst_pad_n) begin
    op_1 <= (rst_pad_n && rst_n) ? dut.u_bridge.op_q : 4'd0;
    op_2 <= rst_pad_n ? op_1 : 4'd0;
    op_3 <= rst_pad_n ? op_2 : 4'd0;
  end
  always_comb begin
    u_flash.recovery = !rst_pad_n || (op_3 <= 4'd7);
    u_ram_a.recovery = !rst_pad_n || (op_3 <= 4'd1);
    u_ram_b.recovery = !rst_pad_n || (op_3 <= 4'd1);
  end

  // A reset cuts a frame at any time, also right behind a clock edge. What the models report while the
  // reset is low is its doing and does not count.
  int excused = 0, at_reset = 0;
  wire [31:0] reported = u_flash.errors + u_ram_a.errors + u_ram_b.errors;
  always @(negedge rst_pad_n) at_reset = reported;
  always @(posedge rst_pad_n) excused = excused + (reported - at_reset);

  always @(negedge rst_pad_n) begin
    #(d_out + 1.0);
    if (powered && (pad_oe != 8'h00)) fail("the pins are not released in reset");
  end

  // --- Program ------------------------------------------------------------------------------------
  initial begin
    if (!$value$plusargs("hex=%s", hexfile)) begin
      $display("TB ERROR: +hex=FILE is required");
      $finish;
    end
    if (!$value$plusargs("tohost=%h", tohost)) tohost = 32'hFFFF_FFFC;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("timeout=%d", timeout));
    void'($value$plusargs("noload=%d", spoil));
    irq_random = ($test$plusargs("irqrand") != 0);
    single     = ($test$plusargs("single") != 0);
  end

  task automatic load_program();
    int fd, w;
    logic [31:0] idx, word;
    string line;
    if (single) u_flash.sr2[1] = 1'b0;
    idx = 32'd0;
    fd  = $fopen(hexfile, "r");
    if (fd == 0) begin
      $display("TB ERROR: cannot read %s", hexfile);
      $finish;
    end
    while ($fgets(line, fd) != 0) begin
      if ($sscanf(line, "@%h", w) == 1) idx = 32'(w);
      else if ($sscanf(line, "%h", word) == 1) begin
        for (int k = 0; k < 4; k++) begin
          if (idx[29:22] == FLASH_TOP) u_flash.poke({8'd0, idx[21:0], 2'(k)}, word[8*k +: 8]);
          else if (idx[29:21] == RAM_TOP) u_ram_a.poke({9'd0, idx[20:0], 2'(k)}, word[8*k +: 8]);
        end
        idx = idx + 32'd1;
      end
    end
    $fclose(fd);
    if (spoil >= 0) u_flash.poke(spoil, u_flash.peek(spoil) ^ 8'h01);
  endtask

  // --- Inputs of the chip ---------------------------------------------------------------------------
  // Bits 5:0 change at random, at any time. Bit 7 is the read-sample option during the start-up wait
  // and random afterwards; bit 6 is the external interrupt.
  logic [31:0] rnd;
  int          irq_wait;
  logic        started;
  assign started = (dut.u_bridge.op_q != 4'd0);

  initial begin
    ui_in = {($test$plusargs("late") != 0), 7'd0};
    #2;
    rnd      = (32'(seed) * 32'h9E37_79B1) | 32'd1;
    irq_wait = 400;
    forever begin
      #(half * 2 * 7 + 1.7);
      rnd = {rnd[30:0], rnd[31] ^ rnd[21] ^ rnd[1] ^ rnd[0]};
      if (started) begin
        if (rnd[4:0] == 5'd0)  ui_in[5:0] = rnd[15:10];
        if (rnd[9:5] == 5'd0)  ui_in[7]   = rnd[16];
      end
      if (irq_random && started) begin
        if (uo_out[6]) begin
          if (ui_in[6]) irq_wait = 40 + int'(rnd[25:16] % 1000);
          ui_in[6] = 1'b0;
        end else if (irq_wait > 0) begin
          irq_wait = irq_wait - 1;
        end else begin
          ui_in[6] = 1'b1;
        end
      end
    end
  end

  // What a read of the input register may return: the pins as they were two or three edges ago.
  logic [7:0] in_1, in_2, in_3, in_4;
  always @(posedge clk) begin
    in_1 <= ui_in;
    in_2 <= in_1;
    in_3 <= in_2;
    in_4 <= in_3;
  end

  // --- Checkers on the core interfaces and the pins ----------------------------------------------------
  logic [7:0] iout, dout;
  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32)) u_ichk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(powered && dut.imem_req_valid), .req_ready_i(powered && dut.imem_req_ready),
    .req_payload_i(dut.imem_req_addr), .rsp_valid_i(powered && dut.imem_rsp_valid), .outstanding_o(iout));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dchk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(powered && dut.dmem_req_valid), .req_ready_i(powered && dut.dmem_req_ready),
    .req_payload_i({dut.dmem_req_addr, dut.dmem_req_we, dut.dmem_req_strb, dut.dmem_req_wdata}),
    .rsp_valid_i(powered && dut.dmem_rsp_valid), .outstanding_o(dout));
  bridge_pin_props u_pins (.clk_i(clk), .rst_ni(rst_n), .uio_out_i(uio_out), .uio_oe_i(uio_oe));

  // --- Lockstep with Spike ---------------------------------------------------------------------------
  import "DPI-C" context function void ls_init(input string hexfile, input string isa, input int reset_pc,
                                                input int system);
  import "DPI-C" context function void ls_set_reg(input int idx, input int value);
  import "DPI-C" context function int ls_record(
    input int cyc, input longint order, input int insn, input bit trap, input bit intr,
    input int pc, input int next_pc,
    input int rs1, input int rs1_val, input int rs2, input int rs2_val, input int rd, input int rd_val,
    input int maddr, input int rmask, input int wmask, input int rdata, input int wdata,
    input bit fault, input int frmask, input int fwmask);
  import "DPI-C" context function void ls_csrs(input int idx, input int old_val, input int new_val);
  import "DPI-C" context function int ls_interrupt(input int cyc, input int cause, input int mip);
  import "DPI-C" context function void ls_finish();

  initial begin
    wait (comparing && rst_n);
    ls_init(hexfile, "rv32e_zicsr_zifencei", 0, 2);
    #1;
    for (int i = 1; i < 16; i++) ls_set_reg(i, dut.u_core.u_regfile.reg_q[i]);
  end

  task automatic send_csrs();
    ls_csrs(0, dut.rvfi_csr_mstatus_rdata,  dut.rvfi_csr_mstatus_wdata);
    ls_csrs(1, dut.rvfi_csr_misa_rdata,     dut.rvfi_csr_misa_wdata);
    ls_csrs(2, dut.rvfi_csr_mie_rdata,      dut.rvfi_csr_mie_wdata);
    ls_csrs(3, dut.rvfi_csr_mtvec_rdata,    dut.rvfi_csr_mtvec_wdata);
    ls_csrs(4, dut.rvfi_csr_mscratch_rdata, dut.rvfi_csr_mscratch_wdata);
    ls_csrs(5, dut.rvfi_csr_mepc_rdata,     dut.rvfi_csr_mepc_wdata);
    ls_csrs(6, dut.rvfi_csr_mcause_rdata,   dut.rvfi_csr_mcause_wdata);
    ls_csrs(7, dut.rvfi_csr_mtval_rdata,    dut.rvfi_csr_mtval_wdata);
    ls_csrs(8, dut.rvfi_csr_mip_rdata,      dut.rvfi_csr_mip_wdata);
    ls_csrs(9, dut.rvfi_csr_mcycle_rdata[31:0],     dut.rvfi_csr_mcycle_wdata[31:0]);
    ls_csrs(10, dut.rvfi_csr_mcycle_rdata[63:32],   dut.rvfi_csr_mcycle_wdata[63:32]);
    ls_csrs(11, dut.rvfi_csr_minstret_rdata[31:0],  dut.rvfi_csr_minstret_wdata[31:0]);
    ls_csrs(12, dut.rvfi_csr_minstret_rdata[63:32], dut.rvfi_csr_minstret_wdata[63:32]);
  endtask

  logic [31:0] stored [int unsigned];                  // RAM words the program wrote
  logic [3:0]  stored_be [int unsigned];
  longint      retired = 0;
  int          interrupts = 0;
  bit          done = 1'b0;
  logic [31:0] exit_code = 32'd0;
  int          drain = 0;

  function automatic logic [31:0] lanes(input logic [3:0] be);
    lanes = {{8{be[3]}}, {8{be[2]}}, {8{be[1]}}, {8{be[0]}}};
  endfunction

  always @(posedge clk) begin
    if (comparing && rst_n && dut.rvfi_ext_irq_valid && !failed) begin
      interrupts <= interrupts + 1;
      send_csrs();
      if (ls_interrupt(cycle, 32'(dut.rvfi_ext_irq_cause), dut.rvfi_ext_irq_mip) != 0) failed = 1'b1;
    end
    if (comparing && rst_n && dut.rvfi_valid && !failed) begin
      retired <= retired + 1;
      send_csrs();
      if (ls_record(cycle, dut.rvfi_order, dut.rvfi_insn, dut.rvfi_trap, dut.rvfi_intr, dut.rvfi_pc_rdata,
                    dut.rvfi_pc_wdata, 32'(dut.rvfi_rs1_addr), dut.rvfi_rs1_rdata, 32'(dut.rvfi_rs2_addr),
                    dut.rvfi_rs2_rdata, 32'(dut.rvfi_rd_addr), dut.rvfi_rd_wdata, dut.rvfi_mem_addr,
                    32'(dut.rvfi_mem_rmask), 32'(dut.rvfi_mem_wmask), dut.rvfi_mem_rdata, dut.rvfi_mem_wdata,
                    dut.rvfi_mem_fault, 32'(dut.rvfi_mem_fault_rmask), 32'(dut.rvfi_mem_fault_wmask)) != 0)
        failed = 1'b1;
      if (dut.rvfi_mem_wmask != 4'd0) begin
        if (dut.rvfi_mem_addr[31:23] == RAM_TOP) begin
          logic [31:0] old, now;
          int unsigned a;
          a   = 32'(dut.rvfi_mem_addr[22:2]);
          old = stored.exists(a) ? stored[a] : 32'd0;
          now = (old & ~lanes(dut.rvfi_mem_wmask)) | (dut.rvfi_mem_wdata & lanes(dut.rvfi_mem_wmask));
          stored[a]    = now;
          stored_be[a] = (stored_be.exists(a) ? stored_be[a] : 4'd0) | dut.rvfi_mem_wmask;
        end
        if (dut.rvfi_mem_addr[31:2] == tohost[31:2]) begin
          if (tohost == GPIO_OUT) begin
            done      <= (dut.rvfi_mem_wdata == 32'hA5) || (dut.rvfi_mem_wdata[7:6] == 2'b11);
            exit_code <= (dut.rvfi_mem_wdata == 32'hA5) ? 32'd1 : 32'(dut.rvfi_mem_wdata[5:0]) << 1;
          end else if (dut.rvfi_mem_wdata != 32'd0) begin
            done      <= 1'b1;
            exit_code <= dut.rvfi_mem_wdata;
          end
        end
      end
    end
  end

  // The GPIO registers, looked at where they are read and written.
  logic [7:0] gpio_model;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      gpio_model <= 8'd0;
    end else begin
      if (dut.dmem_req_valid && dut.dmem_req_ready && dut.dmem_req_we && dut.dmem_req_strb[0] &&
          (dut.dmem_req_addr[31:2] == GPIO_OUT[31:2])) gpio_model <= dut.dmem_req_wdata[7:0];
      if (uo_out != gpio_model) fail("GPIO outputs");
    end
  end

  logic gin_q;
  always @(posedge clk) begin
    gin_q <= powered && rst_n && dut.dmem_req_valid && dut.dmem_req_ready && !dut.dmem_req_we &&
             (dut.dmem_req_addr[31:2] == GPIO_IN[31:2]);
    if (gin_q && powered && rst_n && !failed)
      for (int k = 0; k < 8; k++)
        if ((dut.dmem_rsp_rdata[k] != in_1[k]) && (dut.dmem_rsp_rdata[k] != in_2[k]) &&
            (dut.dmem_rsp_rdata[k] != in_3[k])) fail("GPIO inputs");
  end

  // --- Verdict ------------------------------------------------------------------------------------------
  task automatic finish_run(input string verdict);
    $display("%s cycles=%0d retired=%0d interrupts=%0d", verdict, cycle, retired, interrupts);
    $finish;
  endtask

  always @(negedge clk) begin
    if (rst_n && powered) begin
      if (done) drain <= drain + 1;
      if (failed) begin
        finish_run("TB FAIL checker");
      end else if (cycle >= timeout) begin
        finish_run("TB FAIL timeout");
      end else if (done && (drain >= 200)) begin
        int bytes;
        bytes = 0;
        foreach (stored[a])
          for (int k = 0; k < 4; k++)
            if (stored_be[a][k]) begin
              bytes++;
              if (u_ram_a.peek({9'd0, a[20:0], 2'(k)}) != stored[a][8*k +: 8])
                fail($sformatf("RAM byte %h holds %h, the program stored %h", {9'b0000_0001_0, a[20:0], 2'(k)},
                               u_ram_a.peek({9'd0, a[20:0], 2'(k)}), stored[a][8*k +: 8]));
            end
        if (reported != excused)
          fail($sformatf("the memory models report %0d, %0d and %0d violations", u_flash.errors, u_ram_a.errors, u_ram_b.errors));
        if (u_ram_a.uninit_reads != 0) $display("TB note: %0d RAM bytes read before they were written", u_ram_a.uninit_reads);
        $display("TB memories: %0d RAM bytes compared, quad=%0d late=%0d, model warnings %0d %0d %0d, ignored frames %0d %0d %0d",
                 bytes, dut.u_bridge.quad_q, dut.u_bridge.late_q, u_flash.warnings, u_ram_a.warnings, u_ram_b.warnings,
                 u_flash.ignored_frames, u_ram_a.ignored_frames, u_ram_b.ignored_frames);
        if (!failed) ls_finish();
        if (failed) begin
          finish_run("TB FAIL checker");
        end else if (exit_code == 32'd1) begin
          finish_run("TB PASS");
        end else begin
          $display("TB program reported failure, code %0d", exit_code >> 1);
          finish_run("TB FAIL program");
        end
      end
    end
  end
endmodule
