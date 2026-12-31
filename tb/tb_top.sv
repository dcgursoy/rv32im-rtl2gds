// tb_top: simulation top level (docs/spec.md section 8.1), for Verilator and Icarus Verilog.
//
// Holds the memory models, the protocol checkers, the bus scoreboard, the end-of-test logic
// and the pin-trace writer. Under Verilator the lockstep checker (tb/lockstep.cc) compares
// every RVFI record with Spike through DPI.
//
// Memory map (data and instruction side see the same memory):
//   0x0000_0000 to 0x003F_FFFF   RAM, low bank
//   0x8000_0000 to 0x803F_FFFF   RAM, high bank
//   0x1000_0000                  console: a byte written here is printed (data writes only)
//   0x1000_0004 to 0x1000_0017   interrupt stimulus, see below (data writes only)
//   0x0200_0000 to 0x0200_FFFF   the timer block, inside rvp_full_top; an error on rvp_core
//   anything else                error response
//
// Device under test: rvp_full_top (TOP = 1) or rvp_core alone (TOP = 0). The testbench drives
// all three interrupt inputs of rvp_core; of rvp_full_top it can drive only the external one.
//
// Interrupt stimulus. Sources are named by their mip bit: 3 software, 7 timer, 11 external.
//   0x1000_0004  IRQ_SET   raises the sources whose bits are 1
//   0x1000_0008  IRQ_CLR   lowers them; also cancels what is scheduled for them
//   0x1000_0010  IRQ_AT0   raises the sources in bits 11:0 bits 23:16 cycles later than IRQ_SET
//   0x1000_0014  IRQ_AT1   would, and lowers them again after bits 31:24 cycles (0: never).
//                          Two independent schedules.
// After a write that is transferred in cycle c, IRQ_SET shows on the inputs in cycle c + 1.
//
// Plusargs:
//   +hex=FILE        program image for $readmemh, word index {addr[31], addr[21:2]}
//   +tohost=HEX      a write of 1 there ends the run as passed, any other odd value as failed
//   +mode=N          memory timing, see mem_port.sv (default 0); +imode, +dmode set one port
//   +rdy=N +rsp=N    delays for mode 3; +irdy +irsp +drdy +drsp set one port
//   +seed=N          seed of the memory timing
//   +timeout=N       watchdog in cycles (default 2,000,000)
//   +zeroram         clear the RAM before loading. Without it, words outside the image are random
//                    under Verilator and unknown under Icarus, and Spike's are 0: a test that
//                    reads what nobody wrote is reported. Compiled C does so legitimately (it
//                    copies the padding of a structure along)
//   +defined         nothing in the environment is unknown under Icarus: words outside the image and the
//                    response fields the core has to ignore are numbers that look random and are the same
//                    for every device under test
//   +nolockstep      run without the reference model
//   +inject=N        corrupt the reported result of record N (checks the lockstep checker)
//   +cycles          evaluate the cycle-cost markers of the program (zero-wait runs)
//   +rows            print the hazard rows the program asks for and the rows that occurred
//   +irqrand         raise the interrupt sources at random, some of them only for a while
//   +pintrace=FILE   write every DUT output, every cycle
//   +midreset=N      pull the reset in the middle of cycle N, load the program again and start over;
//                    the pin trace starts over too. For builds without the trace port, because the
//                    scoreboard and the reference model are not reset
//   +retire=FILE     write one line per RVFI record
//
// Markers are HINT instructions (lui x0, value) and do nothing on any RISC-V core:
//   0x1....   start of a timed section
//   0x2nnnn   end of it: nnnn (hex) cycles must have passed between the two commits
//   0x300nn   hazard row nn must have occurred by the end of the run

module tb_top;
  // DUT parameters, set on the simulator's build command line.
  parameter bit          RV32E       = 1'b0;
  parameter bit          EXT_M       = 1'b0;
  parameter int unsigned MUL_STEP    = 8;
  parameter int unsigned FETCH_DEPTH = 3;
  parameter bit          RF_RESET    = 1'b0;
  parameter int unsigned BTB_ENTRIES = 0;
  parameter logic [31:0] RESET_PC    = 32'h8000_0000;
  parameter bit          TOP         = 1'b0;          // 1: rvp_full_top, 0: rvp_core

  localparam int BANK_WORDS = 1 << 20;

  // --- Clock and reset ------------------------------------------------------------------------
  logic clk = 1'b0;
  logic rst_pad_n = 1'b1;
  logic rst_n;                        // the reset the core uses; the memories use it as well
  int   cycle = 0;                    // cycle 0 is the first full cycle out of reset

`ifdef RVP_DUMP
  // Gate-level runs for the power estimate (scripts/gls.py): any clock period, and a dump of all
  // signals of the netlist for a window of cycles, after which the run ends.
  real half = 5.0;
  initial void'($value$plusargs("half=%f", half));
  always #(half) clk = !clk;
`else
  always #5 clk = !clk;
`endif

  initial begin
    #1 rst_pad_n = 1'b0;
    repeat (4) @(posedge clk);
    #1 rst_pad_n = 1'b1;
  end

  always @(posedge clk) if (rst_n) cycle <= cycle + 1;

  // --- Options --------------------------------------------------------------------------------
  string       hexfile, tracefile, retirefile;
  logic [31:0] tohost;
  int          imode, dmode, irdy, irsp, drdy, drsp, seed, timeout, inject;
  bit          check_cycles, check_rows, use_lockstep, irq_random, all_defined;
  int          trace_fd, retire_fd;
  int          midreset = 0;
  logic [31:0] iseed, dseed;

  logic [31:0] mem [0:2*BANK_WORDS-1];

  task automatic fill_defined();
    for (int i = 0; i < 2 * BANK_WORDS; i++) mem[i] = (32'(i) + 32'd1) * 32'h9E37_79B1;
  endtask

  initial begin
    if (!$value$plusargs("hex=%s", hexfile)) begin
      $display("TB ERROR: +hex=FILE is required");
      $finish;
    end
    if ($test$plusargs("zeroram") != 0) begin
      for (int i = 0; i < 2 * BANK_WORDS; i++) mem[i] = 32'd0;
    end
    all_defined = ($test$plusargs("defined") != 0);
    if (all_defined && ($test$plusargs("zeroram") == 0)) fill_defined();
    $readmemh(hexfile, mem);
    if (!$value$plusargs("tohost=%h", tohost)) tohost = 32'hFFFF_FFFC;
    imode = 0; irdy = 0; irsp = 1; seed = 1; timeout = 2000000; inject = -1;
    void'($value$plusargs("mode=%d", imode)); dmode = imode;
    void'($value$plusargs("rdy=%d", irdy));   drdy  = irdy;
    void'($value$plusargs("rsp=%d", irsp));   drsp  = irsp;
    void'($value$plusargs("imode=%d", imode));
    void'($value$plusargs("dmode=%d", dmode));
    void'($value$plusargs("irdy=%d", irdy));
    void'($value$plusargs("irsp=%d", irsp));
    void'($value$plusargs("drdy=%d", drdy));
    void'($value$plusargs("drsp=%d", drsp));
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("timeout=%d", timeout));
    void'($value$plusargs("inject=%d", inject));
    void'($value$plusargs("midreset=%d", midreset));
    iseed = (32'(seed) * 32'h9E37_79B1) | 32'd1;
    dseed = (32'(seed) * 32'h85EB_CA77) ^ 32'hA5A5_0000 | 32'd1;
    check_cycles = ($test$plusargs("cycles") != 0);
    check_rows   = ($test$plusargs("rows") != 0);
    irq_random   = ($test$plusargs("irqrand") != 0);
    trace_fd = 0; retire_fd = 0;
    if ($value$plusargs("pintrace=%s", tracefile)) trace_fd  = $fopen(tracefile, "w");
    if ($value$plusargs("retire=%s", retirefile))  retire_fd = $fopen(retirefile, "w");
`ifdef VERILATOR
    use_lockstep = ($test$plusargs("nolockstep") == 0);
`else
    use_lockstep = 1'b0;
`endif
  end

  // Reset in the middle of a run (docs/spec.md section 6, check 3): at some point within the cycle
  // that depends on its number, for as long as the first one.
  always @(posedge clk) begin
    if ((midreset != 0) && rst_n && (cycle == midreset)) begin
      #(1 + (cycle % 8)) rst_pad_n = 1'b0;
      midreset = 0;
      repeat (4) @(posedge clk);
      if (all_defined) fill_defined();
      $readmemh(hexfile, mem);
      if (trace_fd != 0) begin
        $fclose(trace_fd);
        trace_fd = $fopen(tracefile, "w");
      end
      cycle <= 0;
      #1 rst_pad_n = 1'b1;
    end
  end

  // --- Device under test ----------------------------------------------------------------------
  logic        imem_req_valid, imem_req_ready, imem_rsp_valid, imem_rsp_err;
  logic [31:0] imem_req_addr, imem_rsp_rdata;
  logic        dmem_req_valid, dmem_req_ready, dmem_req_we, dmem_rsp_valid, dmem_rsp_err;
  logic        dmem_port_ready;
  bit          done = 1'b0;         // the program wrote tohost
  logic [31:0] dmem_req_addr, dmem_req_wdata, dmem_rsp_rdata;
  logic [3:0]  dmem_req_strb;

`ifdef RVP_RVFI
  logic        rvfi_valid, rvfi_trap, rvfi_halt, rvfi_intr, rvfi_mem_fault;
  logic [63:0] rvfi_order;
  logic [31:0] rvfi_insn, rvfi_rs1_rdata, rvfi_rs2_rdata, rvfi_rd_wdata, rvfi_pc_rdata,
               rvfi_pc_wdata, rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
  logic [1:0]  rvfi_mode, rvfi_ixl;
  logic [4:0]  rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rd_addr;
  logic [3:0]  rvfi_mem_rmask, rvfi_mem_wmask, rvfi_mem_fault_rmask, rvfi_mem_fault_wmask;
  logic [31:0] rvfi_csr_mstatus_rmask, rvfi_csr_mstatus_wmask, rvfi_csr_mstatus_rdata, rvfi_csr_mstatus_wdata;
  logic [31:0] rvfi_csr_misa_rmask, rvfi_csr_misa_wmask, rvfi_csr_misa_rdata, rvfi_csr_misa_wdata;
  logic [31:0] rvfi_csr_mie_rmask, rvfi_csr_mie_wmask, rvfi_csr_mie_rdata, rvfi_csr_mie_wdata;
  logic [31:0] rvfi_csr_mip_rmask, rvfi_csr_mip_wmask, rvfi_csr_mip_rdata, rvfi_csr_mip_wdata;
  logic [31:0] rvfi_csr_mtvec_rmask, rvfi_csr_mtvec_wmask, rvfi_csr_mtvec_rdata, rvfi_csr_mtvec_wdata;
  logic [31:0] rvfi_csr_mscratch_rmask, rvfi_csr_mscratch_wmask, rvfi_csr_mscratch_rdata, rvfi_csr_mscratch_wdata;
  logic [31:0] rvfi_csr_mepc_rmask, rvfi_csr_mepc_wmask, rvfi_csr_mepc_rdata, rvfi_csr_mepc_wdata;
  logic [31:0] rvfi_csr_mcause_rmask, rvfi_csr_mcause_wmask, rvfi_csr_mcause_rdata, rvfi_csr_mcause_wdata;
  logic [31:0] rvfi_csr_mtval_rmask, rvfi_csr_mtval_wmask, rvfi_csr_mtval_rdata, rvfi_csr_mtval_wdata;
  logic [31:0] rvfi_csr_mcountinhibit_rmask, rvfi_csr_mcountinhibit_wmask, rvfi_csr_mcountinhibit_rdata, rvfi_csr_mcountinhibit_wdata;
  logic [63:0] rvfi_csr_mcycle_rmask, rvfi_csr_mcycle_wmask, rvfi_csr_mcycle_rdata, rvfi_csr_mcycle_wdata;
  logic [63:0] rvfi_csr_minstret_rmask, rvfi_csr_minstret_wmask, rvfi_csr_minstret_rdata, rvfi_csr_minstret_wdata;
  logic        rvfi_ext_irq_valid;
  logic [4:0]  rvfi_ext_irq_cause;
  logic [31:0] rvfi_ext_irq_mip, rvfi_ext_mip;
`endif
  logic        irq_ext, irq_timer, irq_soft;

  // What the checkers look at inside the device, whichever it is
`ifdef VERILATOR
  logic [31:0] dut_reg [1:31];
  logic [31:0] dut_rows;
  int          dut_lat_checked, dut_lat_bad;           // interrupt latency (tb/irq_latency.sv)
  logic [10:0] dut_lat_seen;
`endif

  if (TOP) begin : g_top
    rvp_full_top #(
      .RV32E      (32'(RV32E)),
      .EXT_M      (32'(EXT_M)),
      .MUL_STEP   (MUL_STEP),
      .FETCH_DEPTH(FETCH_DEPTH),
      .RF_RESET   (32'(RF_RESET)),
      .BTB_ENTRIES(BTB_ENTRIES),
      .RESET_PC   (RESET_PC)
    ) dut (
      .clk_i           (clk),
      .rst_ni          (rst_pad_n),
      .rst_sync_no     (rst_n),
      .imem_req_valid_o(imem_req_valid),
      .imem_req_ready_i(imem_req_ready),
      .imem_req_addr_o (imem_req_addr),
      .imem_rsp_valid_i(imem_rsp_valid),
      .imem_rsp_rdata_i(imem_rsp_rdata),
      .imem_rsp_err_i  (imem_rsp_err),
      .dmem_req_valid_o(dmem_req_valid),
      .dmem_req_ready_i(dmem_req_ready),
      .dmem_req_addr_o (dmem_req_addr),
      .dmem_req_we_o   (dmem_req_we),
      .dmem_req_strb_o (dmem_req_strb),
      .dmem_req_wdata_o(dmem_req_wdata),
      .dmem_rsp_valid_i(dmem_rsp_valid),
      .dmem_rsp_rdata_i(dmem_rsp_rdata),
      .dmem_rsp_err_i  (dmem_rsp_err),
`ifdef RVP_RVFI
      .rvfi_valid, .rvfi_order, .rvfi_insn, .rvfi_trap,
      .rvfi_halt, .rvfi_intr, .rvfi_mode, .rvfi_ixl,
      .rvfi_rs1_addr, .rvfi_rs2_addr, .rvfi_rs1_rdata, .rvfi_rs2_rdata,
      .rvfi_rd_addr, .rvfi_rd_wdata, .rvfi_pc_rdata, .rvfi_pc_wdata,
      .rvfi_mem_addr, .rvfi_mem_rmask, .rvfi_mem_wmask, .rvfi_mem_rdata,
      .rvfi_mem_wdata, .rvfi_mem_fault, .rvfi_mem_fault_rmask, .rvfi_mem_fault_wmask,
      .rvfi_csr_mstatus_rmask, .rvfi_csr_mstatus_wmask, .rvfi_csr_mstatus_rdata, .rvfi_csr_mstatus_wdata,
      .rvfi_csr_misa_rmask, .rvfi_csr_misa_wmask, .rvfi_csr_misa_rdata, .rvfi_csr_misa_wdata,
      .rvfi_csr_mie_rmask, .rvfi_csr_mie_wmask, .rvfi_csr_mie_rdata, .rvfi_csr_mie_wdata,
      .rvfi_csr_mip_rmask, .rvfi_csr_mip_wmask, .rvfi_csr_mip_rdata, .rvfi_csr_mip_wdata,
      .rvfi_csr_mtvec_rmask, .rvfi_csr_mtvec_wmask, .rvfi_csr_mtvec_rdata, .rvfi_csr_mtvec_wdata,
      .rvfi_csr_mscratch_rmask, .rvfi_csr_mscratch_wmask, .rvfi_csr_mscratch_rdata, .rvfi_csr_mscratch_wdata,
      .rvfi_csr_mepc_rmask, .rvfi_csr_mepc_wmask, .rvfi_csr_mepc_rdata, .rvfi_csr_mepc_wdata,
      .rvfi_csr_mcause_rmask, .rvfi_csr_mcause_wmask, .rvfi_csr_mcause_rdata, .rvfi_csr_mcause_wdata,
      .rvfi_csr_mtval_rmask, .rvfi_csr_mtval_wmask, .rvfi_csr_mtval_rdata, .rvfi_csr_mtval_wdata,
      .rvfi_csr_mcountinhibit_rmask, .rvfi_csr_mcountinhibit_wmask, .rvfi_csr_mcountinhibit_rdata, .rvfi_csr_mcountinhibit_wdata,
      .rvfi_csr_mcycle_rmask, .rvfi_csr_mcycle_wmask, .rvfi_csr_mcycle_rdata, .rvfi_csr_mcycle_wdata,
      .rvfi_csr_minstret_rmask, .rvfi_csr_minstret_wmask, .rvfi_csr_minstret_rdata, .rvfi_csr_minstret_wdata,
      .rvfi_ext_irq_valid, .rvfi_ext_irq_cause, .rvfi_ext_irq_mip, .rvfi_ext_mip,
`endif
      .irq_ext_i       (irq_ext)
    );
`ifdef VERILATOR
    for (genvar i = 1; i < 32; i++) begin : g_reg
      if (RV32E && (i > 15)) begin : g_none
        assign dut_reg[i] = 32'd0;
      end else begin : g_some
        assign dut_reg[i] = dut.u_core.u_regfile.reg_q[i];
      end
    end
`ifdef RVP_RVFI
    assign dut_rows = dut.u_core.u_cover.rows_hit;
    assign dut_lat_checked = dut.u_core.u_latency.checked;
    assign dut_lat_bad     = dut.u_core.u_latency.bad;
    assign dut_lat_seen    = dut.u_core.u_latency.seen;
`endif
`endif
  end else begin : g_core
    rvp_core #(
      .RV32E      (32'(RV32E)),
      .EXT_M      (32'(EXT_M)),
      .MUL_STEP   (MUL_STEP),
      .FETCH_DEPTH(FETCH_DEPTH),
      .RF_RESET   (32'(RF_RESET)),
      .BTB_ENTRIES(BTB_ENTRIES),
      .RESET_PC   (RESET_PC)
    ) dut (
      .clk_i           (clk),
      .rst_ni          (rst_pad_n),
      .imem_req_valid_o(imem_req_valid),
      .imem_req_ready_i(imem_req_ready),
      .imem_req_addr_o (imem_req_addr),
      .imem_rsp_valid_i(imem_rsp_valid),
      .imem_rsp_rdata_i(imem_rsp_rdata),
      .imem_rsp_err_i  (imem_rsp_err),
      .dmem_req_valid_o(dmem_req_valid),
      .dmem_req_ready_i(dmem_req_ready),
      .dmem_req_addr_o (dmem_req_addr),
      .dmem_req_we_o   (dmem_req_we),
      .dmem_req_strb_o (dmem_req_strb),
      .dmem_req_wdata_o(dmem_req_wdata),
      .dmem_rsp_valid_i(dmem_rsp_valid),
      .dmem_rsp_rdata_i(dmem_rsp_rdata),
      .dmem_rsp_err_i  (dmem_rsp_err),
`ifdef RVP_RVFI
      .rvfi_valid, .rvfi_order, .rvfi_insn, .rvfi_trap,
      .rvfi_halt, .rvfi_intr, .rvfi_mode, .rvfi_ixl,
      .rvfi_rs1_addr, .rvfi_rs2_addr, .rvfi_rs1_rdata, .rvfi_rs2_rdata,
      .rvfi_rd_addr, .rvfi_rd_wdata, .rvfi_pc_rdata, .rvfi_pc_wdata,
      .rvfi_mem_addr, .rvfi_mem_rmask, .rvfi_mem_wmask, .rvfi_mem_rdata,
      .rvfi_mem_wdata, .rvfi_mem_fault, .rvfi_mem_fault_rmask, .rvfi_mem_fault_wmask,
      .rvfi_csr_mstatus_rmask, .rvfi_csr_mstatus_wmask, .rvfi_csr_mstatus_rdata, .rvfi_csr_mstatus_wdata,
      .rvfi_csr_misa_rmask, .rvfi_csr_misa_wmask, .rvfi_csr_misa_rdata, .rvfi_csr_misa_wdata,
      .rvfi_csr_mie_rmask, .rvfi_csr_mie_wmask, .rvfi_csr_mie_rdata, .rvfi_csr_mie_wdata,
      .rvfi_csr_mip_rmask, .rvfi_csr_mip_wmask, .rvfi_csr_mip_rdata, .rvfi_csr_mip_wdata,
      .rvfi_csr_mtvec_rmask, .rvfi_csr_mtvec_wmask, .rvfi_csr_mtvec_rdata, .rvfi_csr_mtvec_wdata,
      .rvfi_csr_mscratch_rmask, .rvfi_csr_mscratch_wmask, .rvfi_csr_mscratch_rdata, .rvfi_csr_mscratch_wdata,
      .rvfi_csr_mepc_rmask, .rvfi_csr_mepc_wmask, .rvfi_csr_mepc_rdata, .rvfi_csr_mepc_wdata,
      .rvfi_csr_mcause_rmask, .rvfi_csr_mcause_wmask, .rvfi_csr_mcause_rdata, .rvfi_csr_mcause_wdata,
      .rvfi_csr_mtval_rmask, .rvfi_csr_mtval_wmask, .rvfi_csr_mtval_rdata, .rvfi_csr_mtval_wdata,
      .rvfi_csr_mcountinhibit_rmask, .rvfi_csr_mcountinhibit_wmask, .rvfi_csr_mcountinhibit_rdata, .rvfi_csr_mcountinhibit_wdata,
      .rvfi_csr_mcycle_rmask, .rvfi_csr_mcycle_wmask, .rvfi_csr_mcycle_rdata, .rvfi_csr_mcycle_wdata,
      .rvfi_csr_minstret_rmask, .rvfi_csr_minstret_wmask, .rvfi_csr_minstret_rdata, .rvfi_csr_minstret_wdata,
      .rvfi_ext_irq_valid, .rvfi_ext_irq_cause, .rvfi_ext_irq_mip, .rvfi_ext_mip,
`endif
      .irq_ext_i       (irq_ext),
      .irq_soft_i      (irq_soft),
      .irq_timer_i     (irq_timer)
    );
    assign rst_n = rst_pad_n;
`ifdef VERILATOR
    for (genvar i = 1; i < 32; i++) begin : g_reg
      if (RV32E && (i > 15)) begin : g_none
        assign dut_reg[i] = 32'd0;
      end else begin : g_some
        assign dut_reg[i] = dut.u_regfile.reg_q[i];
      end
    end
`ifdef RVP_RVFI
    assign dut_rows = dut.u_cover.rows_hit;
    assign dut_lat_checked = dut.u_latency.checked;
    assign dut_lat_bad     = dut.u_latency.bad;
    assign dut_lat_seen    = dut.u_latency.seen;
`endif
`endif
  end

  // --- Memory ---------------------------------------------------------------------------------
  function automatic logic in_ram(input logic [31:0] a);
    in_ram = (a[30:22] == 9'd0);
  endfunction

  function automatic logic [20:0] widx(input logic [31:0] a);
    widx = {a[31], a[21:2]};
  endfunction

  localparam logic [31:0] CONSOLE = 32'h1000_0000;
  localparam logic [31:0] IRQ_SET = 32'h1000_0004;
  localparam logic [31:0] IRQ_CLR = 32'h1000_0008;
  localparam logic [31:0] IRQ_AT0 = 32'h1000_0010;
  localparam logic [31:0] IRQ_AT1 = 32'h1000_0014;

  // The write-only words of the testbench
  function automatic logic is_tbdev(input logic [31:0] a);
    is_tbdev = (a[31:2] == CONSOLE[31:2]) || (a[31:2] == IRQ_SET[31:2]) || (a[31:2] == IRQ_CLR[31:2]) ||
               (a[31:2] == IRQ_AT0[31:2]) || (a[31:2] == IRQ_AT1[31:2]);
  endfunction

  function automatic logic in_timer(input logic [31:0] a);
    in_timer = TOP && (a[31:16] == 16'h0200);
  endfunction

  logic        ixfer, dxfer, dacc_err;
  logic [31:0] dword, dacc_rdata, dlanes, lane_fill;

  assign ixfer = imem_req_valid && imem_req_ready;
  assign dxfer = dmem_req_valid && dmem_req_ready;

  assign dlanes = {{8{dmem_req_strb[3]}}, {8{dmem_req_strb[2]}},
                   {8{dmem_req_strb[1]}}, {8{dmem_req_strb[0]}}};
  assign dacc_err = !(in_ram(dmem_req_addr) ||
                      (dmem_req_we && is_tbdev(dmem_req_addr)));
  assign dword = in_ram(dmem_req_addr) ? mem[widx(dmem_req_addr)] : 32'd0;

  // Lanes the core did not ask for, and all lanes of a store response, are garbage.
`ifdef __ICARUS__
  assign lane_fill = 32'hxxxx_xxxx;
`else
  always @(posedge clk) lane_fill <= $urandom;
`endif
  assign dacc_rdata = dmem_req_we ? lane_fill : (dword & dlanes) | (lane_fill & ~dlanes);

  mem_port u_imem (
    .clk_i(clk), .rst_ni(rst_n), .seed_i(iseed), .mode_i(imode), .cfg_rdy_i(irdy), .cfg_rsp_i(irsp),
    .defined_i(all_defined),
    .req_valid_i(imem_req_valid), .req_ready_o(imem_req_ready),
    .acc_rdata_i(in_ram(imem_req_addr) ? mem[widx(imem_req_addr)] : 32'd0),
    .acc_err_i  (!in_ram(imem_req_addr)),
    .rsp_valid_o(imem_rsp_valid), .rsp_rdata_o(imem_rsp_rdata), .rsp_err_o(imem_rsp_err));

  // Once the result is written the memory takes no more data requests, so the run can drain. The
  // environment of riscv-tests goes on storing for ever.
  assign dmem_req_ready = dmem_port_ready && !done;

  mem_port u_dmem (
    .clk_i(clk), .rst_ni(rst_n), .seed_i(dseed), .mode_i(dmode), .cfg_rdy_i(drdy), .cfg_rsp_i(drsp),
    .defined_i(all_defined),
    .req_valid_i(dmem_req_valid && !done), .req_ready_o(dmem_port_ready),
    .acc_rdata_i(dacc_rdata), .acc_err_i(dacc_err),
    .rsp_valid_o(dmem_rsp_valid), .rsp_rdata_o(dmem_rsp_rdata), .rsp_err_o(dmem_rsp_err));

  always @(posedge clk) begin
    if (rst_n && dxfer && dmem_req_we) begin
      if (in_ram(dmem_req_addr))
        mem[widx(dmem_req_addr)] <= (dword & ~dlanes) | (dmem_req_wdata & dlanes);
      else if (dmem_req_addr[31:2] == CONSOLE[31:2])
        $write("%c", dmem_req_wdata[7:0]);
    end
  end

  // --- Interrupt stimulus -----------------------------------------------------------------------
  logic [2:0]  lvl;                    // external, timer, software
  logic [2:0]  at_src [0:1];
  logic [7:0]  at_dly [0:1], at_len [0:1];
  logic [1:0]  at_on, at_up;           // schedule active, and past its start
  logic [2:0]  dev_bits;
  logic        dev_we;
  logic [31:0] irnd;                   // random stream of its own, so that timing stays the same
  int          rnd_wait [0:2];         // retirements until the source rises, or cycles until it falls
  logic [2:0]  rnd_drop;               // the source falls by itself

  assign {irq_ext, irq_timer, irq_soft} = lvl;
  assign dev_bits = {dmem_req_wdata[11], dmem_req_wdata[7], dmem_req_wdata[3]};
  assign dev_we   = dxfer && dmem_req_we;

  logic [2:0] lvl_n;
  int         gap;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lvl   <= 3'd0;
      at_on <= 2'd0;
      at_up <= 2'd0;
      irnd  <= iseed ^ 32'h5A17_3C09 | 32'd1;
      rnd_drop <= 3'd0;
      for (int i = 0; i < 3; i++) rnd_wait[i] <= 20 + 30 * i;
    end else begin
      lvl_n = lvl;
      irnd  <= {irnd[30:0], irnd[31] ^ irnd[21] ^ irnd[1] ^ irnd[0]};
      for (int k = 0; k < 2; k++) begin
        if (at_on[k]) begin
          if (!at_up[k]) begin
            if (at_dly[k] <= 8'd1) begin
              lvl_n    = lvl_n | at_src[k];
              at_up[k] <= 1'b1;
              if (at_len[k] == 8'd0) at_on[k] <= 1'b0;
            end
            at_dly[k] <= at_dly[k] - 8'd1;
          end else begin
            if (at_len[k] <= 8'd1) begin
              lvl_n    = lvl_n & ~at_src[k];
              at_on[k] <= 1'b0;
            end
            at_len[k] <= at_len[k] - 8'd1;
          end
        end
      end
      if (irq_random) begin
        for (int i = 0; i < 3; i++) begin
          gap = int'((irnd >> (5 * i)) & 32'h7F);
          if (!lvl[i]) begin
`ifdef RVP_RVFI
            if (rvfi_valid) rnd_wait[i] <= rnd_wait[i] - 1;
`endif
            if (rnd_wait[i] <= 0) begin
              lvl_n[i]    = 1'b1;
              rnd_drop[i] <= irnd[20 + i] && irnd[24 + i];
              rnd_wait[i] <= gap % 24;
            end
          end else if (rnd_drop[i]) begin
            rnd_wait[i] <= rnd_wait[i] - 1;
            if (rnd_wait[i] <= 0) begin
              lvl_n[i]    = 1'b0;
              rnd_wait[i] <= 40 + gap;
            end
          end
        end
      end
      if (dev_we && (dmem_req_addr[31:2] == IRQ_SET[31:2])) lvl_n = lvl_n | dev_bits;
      if (dev_we && (dmem_req_addr[31:2] == IRQ_CLR[31:2])) begin
        lvl_n = lvl_n & ~dev_bits;
        for (int k = 0; k < 2; k++) if ((at_src[k] & dev_bits) != 0) at_on[k] <= 1'b0;
        for (int i = 0; i < 3; i++) if (dev_bits[i]) rnd_wait[i] <= 40 + int'((irnd >> (5 * i)) & 32'h7F);
      end
      for (int k = 0; k < 2; k++) begin
        if (dev_we && (dmem_req_addr[31:2] == (k == 0 ? IRQ_AT0[31:2] : IRQ_AT1[31:2]))) begin
          at_src[k] <= dev_bits;
          at_dly[k] <= dmem_req_wdata[23:16];
          at_len[k] <= dmem_req_wdata[31:24];
          at_on[k]  <= 1'b1;
          at_up[k]  <= 1'b0;
          if (dmem_req_wdata[23:16] == 8'd0) begin
            lvl_n     = lvl_n | dev_bits;
            at_up[k] <= 1'b1;
            at_on[k] <= (dmem_req_wdata[31:24] != 8'd0);
          end
        end
      end
      lvl <= lvl_n;
    end
  end

  // --- Protocol checkers ----------------------------------------------------------------------
  // A flop in a simulation takes its asynchronous reset at an edge, not from the level. When the
  // reset synchroniser powers up holding 0, the core's reset is low from the start without ever
  // falling, and its flops keep their random power-up values until the first clock edge. (On
  // silicon the level resets them.) So the pins are looked at from the second edge on.
  logic powered = 1'b0;
  always @(posedge clk) powered <= 1'b1;

  logic [7:0] iout, dout;

  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32)) u_ichk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(imem_req_valid && powered), .req_ready_i(imem_req_ready && powered),
    .req_payload_i(imem_req_addr), .rsp_valid_i(imem_rsp_valid && powered), .outstanding_o(iout));

  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dchk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(dmem_req_valid && powered), .req_ready_i(dmem_req_ready && powered),
    .req_payload_i({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}),
    .rsp_valid_i(dmem_rsp_valid && powered), .outstanding_o(dout));

  // Shape of a data request (section 4.4): legal byte lanes that contain the byte address,
  // and zero on every write-data lane that is not used. After the first cycle out of reset
  // no valid may be unknown (section 6, check 2).
  always @(posedge clk) begin
    if (rst_n && dmem_req_valid) begin
      a_strb: assert ((dmem_req_strb == 4'b1111) || (dmem_req_strb == 4'b0011) ||
                      (dmem_req_strb == 4'b1100) || (dmem_req_strb == 4'b0001) ||
                      (dmem_req_strb == 4'b0010) || (dmem_req_strb == 4'b0100) ||
                      (dmem_req_strb == 4'b1000));
      a_lane:  assert (dmem_req_strb[dmem_req_addr[1:0]]);
      a_timer: assert (!in_timer(dmem_req_addr));        // the timer's requests stay inside
      a_wdata: assert ((dmem_req_wdata & ~(dmem_req_we ? dlanes : 32'd0)) == 32'd0);
    end
    if (rst_n) begin
      a_known_valids: assert ((^{imem_req_valid, dmem_req_valid}) !== 1'bx);
      a_known_iaddr:  assert (!imem_req_valid || ((^imem_req_addr) !== 1'bx));
      a_known_dreq:   assert (!dmem_req_valid || ((^{dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}) !== 1'bx));
      a_ialigned:     assert (!imem_req_valid || (imem_req_addr[1:0] == 2'b00));
    end
  end

  // --- End of test ----------------------------------------------------------------------------
  bit          failed = 1'b0;       // set by any checker
  logic [31:0] exit_code = 32'd0;
  int          drain = 0;
  longint      retired = 0;
  int          interrupts = 0;

  task automatic finish_run(input string verdict);
    $display("%s cycles=%0d retired=%0d interrupts=%0d", verdict, cycle, retired, interrupts);
    if (trace_fd != 0)  $fclose(trace_fd);
    if (retire_fd != 0) $fclose(retire_fd);
    $finish;
  endtask

  always @(posedge clk) begin
    if (rst_n && !done && dxfer && dmem_req_we && (dmem_req_addr == tohost) && dmem_req_wdata != 0) begin
      done      <= 1'b1;
      exit_code <= dmem_req_wdata;
    end
    if (done) drain <= (dout == 8'd0) ? drain + 1 : 0;
    if (rst_n && cycle >= timeout) finish_run("TB FAIL timeout");
  end

`ifdef RVP_RVFI
  // --- Bus scoreboard -------------------------------------------------------------------------
  // Every transferred data request matches exactly one record, in order: address, direction,
  // lanes, write data and the lanes read. An error response has to be reported as a fault.
  localparam int SB = 8;
  logic [31:0] sb_addr [0:SB-1], sb_wdata [0:SB-1], sb_rdata [0:SB-1];
  logic [3:0]  sb_strb [0:SB-1];
  logic        sb_we [0:SB-1], sb_err [0:SB-1];
  int          sb_wr = 0, sb_rd = 0;
  int          retire_cycle_mark = -1;
  logic [31:0] rows_needed = 32'd0;
  int          timed_sections = 0;

  logic        rec_mem;
  assign rec_mem = rvfi_valid && !in_timer(rvfi_mem_addr) &&
                                 ((rvfi_mem_rmask != 0) || (rvfi_mem_wmask != 0) ||
                                  (rvfi_mem_fault_rmask != 0) || (rvfi_mem_fault_wmask != 0));

  task automatic sb_fail(input string what);
    $display("TB scoreboard: %s at order %0d pc %h", what, rvfi_order, rvfi_pc_rdata);
    failed = 1'b1;
  endtask

  always @(posedge clk) begin
    if (rst_n) begin
      if (dxfer) begin
        sb_addr[sb_wr % SB]  <= dmem_req_addr;
        sb_wdata[sb_wr % SB] <= dmem_req_wdata;
        sb_rdata[sb_wr % SB] <= dword & dlanes;
        sb_strb[sb_wr % SB]  <= dmem_req_strb;
        sb_we[sb_wr % SB]    <= dmem_req_we;
        sb_err[sb_wr % SB]   <= dacc_err;
        sb_wr <= sb_wr + 1;
      end
      if (rec_mem) begin
        if (sb_rd == sb_wr) sb_fail("record without a bus transfer");
        else begin
          if ({rvfi_mem_addr[31:2]} != sb_addr[sb_rd % SB][31:2]) sb_fail("address");
          if (sb_err[sb_rd % SB]) begin
            if ((sb_we[sb_rd % SB] ? rvfi_mem_fault_wmask : rvfi_mem_fault_rmask) != sb_strb[sb_rd % SB] ||
                !rvfi_mem_fault || !rvfi_trap || (rvfi_mem_rmask != 0) || (rvfi_mem_wmask != 0))
              sb_fail("error response not reported as a fault");
            if (sb_we[sb_rd % SB] && (rvfi_mem_wdata != sb_wdata[sb_rd % SB])) sb_fail("data of a faulting store");
          end else if (sb_we[sb_rd % SB]) begin
            if ((rvfi_mem_wmask != sb_strb[sb_rd % SB]) || (rvfi_mem_rmask != 0)) sb_fail("store lanes");
            if (rvfi_mem_wdata != sb_wdata[sb_rd % SB]) sb_fail("store data");
          end else begin
            if ((rvfi_mem_rmask != sb_strb[sb_rd % SB]) || (rvfi_mem_wmask != 0)) sb_fail("load lanes");
            if (rvfi_mem_rdata != sb_rdata[sb_rd % SB]) sb_fail("load data");
          end
        end
        sb_rd <= sb_rd + 1;
      end
      if (rvfi_valid) begin
        retired <= retired + 1;
        if (rvfi_order != 64'(retired)) sb_fail("rvfi_order");
        if (rvfi_ext_irq_valid) sb_fail("an instruction and an interrupt in the same cycle");
        if (retire_fd != 0)
          $fwrite(retire_fd, "%0d %h %h %b x%0d %h %h\n", cycle, rvfi_pc_rdata, rvfi_insn, rvfi_trap,
                  rvfi_rd_addr, rvfi_rd_wdata, rvfi_pc_wdata);
      end
      if (rvfi_ext_irq_valid) begin
        interrupts <= interrupts + 1;
        if (retire_fd != 0) $fwrite(retire_fd, "%0d interrupt %0d mepc %h\n", cycle, rvfi_ext_irq_cause, rvfi_csr_mepc_wdata);
      end
      if (rvfi_valid) begin
        // Markers
        if (!rvfi_trap && (rvfi_insn[11:0] == 12'h037)) begin
          case (rvfi_insn[31:28])
            4'h1: retire_cycle_mark <= cycle;
            4'h2: if (check_cycles) begin
              timed_sections <= timed_sections + 1;
              if (cycle - retire_cycle_mark != int'(rvfi_insn[27:12])) begin
                $display("TB cycle cost: section ending at pc %h took %0d cycles, expected %0d",
                         rvfi_pc_rdata, cycle - retire_cycle_mark, rvfi_insn[27:12]);
                failed = 1'b1;
              end
            end
            4'h3: rows_needed[rvfi_insn[16:12]] <= 1'b1;
            default: ;
          endcase
        end
      end
    end
  end
`endif

`ifdef RVP_RVFI
  // --- Models of the counters and of mip --------------------------------------------------------
  // Spike counts instructions where the core counts cycles, and has no mcountinhibit, so these
  // registers are compared with a model written here from section 3.2. It follows the program
  // through the instruction words and operands of the trace, not through the CSR groups.
  logic [63:0] m_cycle, m_instret, m_new;
  logic        m_stop_cy, m_stop_ir;
  logic [2:0]  lvl_q;
  logic [11:0] c_addr;
  logic        c_insn, c_we;
  logic [31:0] c_opnd, c_old, c_new;

  assign c_insn = rvfi_valid && !rvfi_trap && (rvfi_insn[6:0] == 7'h73) && (rvfi_insn[14:12] != 3'd0);
  assign c_we   = c_insn && ((rvfi_insn[13:12] == 2'b01) || (rvfi_insn[19:15] != 5'd0));
  assign c_addr = rvfi_insn[31:20];
  assign c_opnd = rvfi_insn[14] ? {27'd0, rvfi_insn[19:15]} : rvfi_rs1_rdata;
  always_comb begin
    case (c_addr)
      12'hB00: c_old = m_cycle[31:0];
      12'hB80: c_old = m_cycle[63:32];
      12'hB02: c_old = m_instret[31:0];
      12'hB82: c_old = m_instret[63:32];
      12'h320: c_old = {29'd0, m_stop_ir, 1'b0, m_stop_cy};
      default: c_old = 32'd0;
    endcase
    case (rvfi_insn[13:12])
      2'b01:   c_new = c_opnd;
      2'b10:   c_new = c_old | c_opnd;
      default: c_new = c_old & ~c_opnd;
    endcase
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_cycle   <= 64'd0;
      m_instret <= 64'd0;
      m_stop_cy <= 1'b0;
      m_stop_ir <= 1'b0;
      lvl_q     <= 3'd0;
    end else begin
      lvl_q <= lvl;
      if (!TOP && ({rvfi_ext_mip[11], rvfi_ext_mip[7], rvfi_ext_mip[3]} != lvl_q)) begin
        $display("TB model: mip %h does not show the inputs of the last cycle (%b)", rvfi_ext_mip, lvl_q);
        failed = 1'b1;
      end
      if (rvfi_valid) begin
        if (rvfi_csr_mcycle_rdata != m_cycle) sb_fail("mcycle differs from the model");
        if (rvfi_csr_minstret_rdata != m_instret) sb_fail("minstret differs from the model");
        if (rvfi_csr_mcountinhibit_rdata != {29'd0, m_stop_ir, 1'b0, m_stop_cy}) sb_fail("mcountinhibit differs from the model");
        if (c_insn && (rvfi_rd_addr != 5'd0) && (rvfi_rd_wdata != c_old) &&
            ((c_addr[11:8] == 4'hB) || (c_addr == 12'h320))) sb_fail("counter read differs from the model");
      end
      m_new = m_stop_cy ? m_cycle : m_cycle + 64'd1;
      if (c_we && (c_addr == 12'hB00)) m_new = {m_cycle[63:32], c_new};
      if (c_we && (c_addr == 12'hB80)) m_new = {c_new, m_cycle[31:0]};
      m_cycle <= m_new;
      m_new = (rvfi_valid && !rvfi_trap && !m_stop_ir) ? m_instret + 64'd1 : m_instret;
      if (c_we && (c_addr == 12'hB02)) m_new = {m_instret[63:32], c_new};
      if (c_we && (c_addr == 12'hB82)) m_new = {c_new, m_instret[31:0]};
      m_instret <= m_new;
      if (c_we && (c_addr == 12'h320)) begin
        m_stop_cy <= c_new[0];
        m_stop_ir <= c_new[2];
      end
    end
  end
`endif

  // --- Lockstep with Spike (Verilator only) ---------------------------------------------------
`ifdef VERILATOR
`ifdef RVP_RVFI
  import "DPI-C" context function void ls_init(input string hexfile, input string isa, input int reset_pc,
                                                input int system);
  import "DPI-C" context function void ls_set_reg(input int idx, input int value);
  import "DPI-C" context function int ls_record(
    input int cyc, input longint order, input int insn, input bit trap, input bit intr,
    input int pc, input int next_pc,
    input int rs1, input int rs1_val, input int rs2, input int rs2_val, input int rd, input int rd_val,
    input int maddr, input int rmask, input int wmask, input int rdata, input int wdata,
    input bit fault, input int frmask, input int fwmask);
  // The CSR groups of a record, or of an interrupt, before and after it
  import "DPI-C" context function void ls_csrs(input int idx, input int old_val, input int new_val);
  import "DPI-C" context function int ls_interrupt(input int cyc, input int cause, input int mip);
  import "DPI-C" context function void ls_finish();

  task automatic send_csrs();
    ls_csrs(0, rvfi_csr_mstatus_rdata,  rvfi_csr_mstatus_wdata);
    ls_csrs(1, rvfi_csr_misa_rdata,     rvfi_csr_misa_wdata);
    ls_csrs(2, rvfi_csr_mie_rdata,      rvfi_csr_mie_wdata);
    ls_csrs(3, rvfi_csr_mtvec_rdata,    rvfi_csr_mtvec_wdata);
    ls_csrs(4, rvfi_csr_mscratch_rdata, rvfi_csr_mscratch_wdata);
    ls_csrs(5, rvfi_csr_mepc_rdata,     rvfi_csr_mepc_wdata);
    ls_csrs(6, rvfi_csr_mcause_rdata,   rvfi_csr_mcause_wdata);
    ls_csrs(7, rvfi_csr_mtval_rdata,    rvfi_csr_mtval_wdata);
    ls_csrs(8, rvfi_csr_mip_rdata,      rvfi_csr_mip_wdata);
    ls_csrs(9, rvfi_csr_mcycle_rdata[31:0],     rvfi_csr_mcycle_wdata[31:0]);
    ls_csrs(10, rvfi_csr_mcycle_rdata[63:32],   rvfi_csr_mcycle_wdata[63:32]);
    ls_csrs(11, rvfi_csr_minstret_rdata[31:0],  rvfi_csr_minstret_wdata[31:0]);
    ls_csrs(12, rvfi_csr_minstret_rdata[63:32], rvfi_csr_minstret_wdata[63:32]);
  endtask

  string isa;
  initial begin
    isa = {"rv32", RV32E ? "e" : "i", EXT_M ? "m" : "", "_zicsr_zifencei"};
    @(posedge rst_n);
    if (use_lockstep) begin
      ls_init(hexfile, isa, RESET_PC, 32'(TOP));
      // Registers that were never written hold random values; the reference gets the same.
      for (int i = 1; i < (RV32E ? 16 : 32); i++) ls_set_reg(i, dut_reg[i]);
    end
  end

  always @(posedge clk) begin
    if (rst_n && rvfi_ext_irq_valid && use_lockstep && !failed) begin
      send_csrs();
      if (ls_interrupt(cycle, 32'(rvfi_ext_irq_cause), rvfi_ext_irq_mip) != 0) failed = 1'b1;
    end
    if (rst_n && rvfi_valid && use_lockstep && !failed) begin
      send_csrs();
      if (ls_record(cycle, rvfi_order, rvfi_insn, rvfi_trap, rvfi_intr, rvfi_pc_rdata, rvfi_pc_wdata,
                    32'(rvfi_rs1_addr), rvfi_rs1_rdata, 32'(rvfi_rs2_addr), rvfi_rs2_rdata,
                    32'(rvfi_rd_addr),
                    (retired == longint'(inject)) ? rvfi_rd_wdata ^ 32'h1 : rvfi_rd_wdata,
                    rvfi_mem_addr, 32'(rvfi_mem_rmask), 32'(rvfi_mem_wmask), rvfi_mem_rdata, rvfi_mem_wdata,
                    rvfi_mem_fault, 32'(rvfi_mem_fault_rmask), 32'(rvfi_mem_fault_wmask)) != 0) begin
        failed = 1'b1;
      end
    end
  end
`endif
`endif

  // Verdict. A failed checker stops the run in the cycle it is found; otherwise the run ends
  // a few cycles after the tohost write, when the last bus response and record are through.
`ifdef VERILATOR
`ifdef RVP_RVFI
  logic zero_wait;
  assign zero_wait = (imode == 0) && (dmode == 0);
  always @(posedge clk) if (rst_n && zero_wait && (dut_lat_bad != 0)) failed = 1'b1;
`endif
`endif

  always @(negedge clk) begin
    if (rst_n) begin
      if (failed) begin
        finish_run("TB FAIL checker");
      end else if (done && (drain >= 6)) begin
`ifdef RVP_RVFI
        if (sb_wr != sb_rd) begin
          $display("TB scoreboard: %0d bus transfers without a record", sb_wr - sb_rd);
          finish_run("TB FAIL checker");
        end else
`endif
        if (exit_code == 32'd1) begin
`ifdef VERILATOR
`ifdef RVP_RVFI
          if (check_rows) $display("TB rows needed=%h hit=%h", rows_needed, dut_rows);
          if (zero_wait) $display("TB latency checked=%0d situations=%h", dut_lat_checked, dut_lat_seen);
          if (use_lockstep) ls_finish();
`endif
`endif
`ifdef RVP_RVFI
          if (check_cycles) $display("TB timed sections: %0d", timed_sections);
`endif
          finish_run("TB PASS");
        end else begin
          $display("TB program reported failure, code %0d", exit_code >> 1);
          finish_run("TB FAIL program");
        end
      end
    end
  end

`ifdef RVP_DUMP
  string vcdfile;
  int    vcd_from = 0, vcd_len = 0;
  initial begin
    if ($value$plusargs("vcd=%s", vcdfile)) begin
      void'($value$plusargs("vcdfrom=%d", vcd_from));
      void'($value$plusargs("vcdlen=%d", vcd_len));
      wait (rst_n && (cycle == vcd_from));
      $dumpfile(vcdfile);
      $dumpvars(1, g_top.dut.u_netlist);           // nets only, not the inside of the cells
      wait (cycle == vcd_from + vcd_len);
      $dumpflush;
      $display("TB window of %0d cycles dumped, %0d in all", vcd_len, cycle);
      $finish;
    end
  end
`endif

  // --- Pin trace ------------------------------------------------------------------------------
  // Sampled at the end of each cycle, before the clock edge changes anything.
  always @(posedge clk) begin
    if (rst_n && (trace_fd != 0))
      $fwrite(trace_fd, "%b %h %b %h %b %h %h\n", imem_req_valid, imem_req_addr,
              dmem_req_valid, dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata);
  end

endmodule
