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
//   anything else                error response
//
// Plusargs:
//   +hex=FILE        program image for $readmemh, word index {addr[31], addr[21:2]}
//   +tohost=HEX      a write of 1 there ends the run as passed, any other odd value as failed
//   +mode=N          memory timing, see mem_port.sv (default 0); +imode, +dmode set one port
//   +rdy=N +rsp=N    delays for mode 3; +irdy +irsp +drdy +drsp set one port
//   +seed=N          seed of the memory timing
//   +timeout=N       watchdog in cycles (default 2,000,000)
//   +nolockstep      run without the reference model
//   +inject=N        corrupt the reported result of record N (checks the lockstep checker)
//   +cycles          evaluate the cycle-cost markers of the program (zero-wait runs)
//   +rows            print the hazard rows the program asks for and the rows that occurred
//   +pintrace=FILE   write every DUT output, every cycle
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
  parameter logic [31:0] RESET_PC    = 32'h8000_0000;

  localparam int BANK_WORDS = 1 << 20;

  // --- Clock and reset ------------------------------------------------------------------------
  logic clk = 1'b0;
  logic rst_n = 1'b1;
  int   cycle = 0;                    // cycle 0 is the first full cycle out of reset

  always #5 clk = !clk;

  initial begin
    #1 rst_n = 1'b0;
    repeat (4) @(posedge clk);
    #1 rst_n = 1'b1;
  end

  always @(posedge clk) if (rst_n) cycle <= cycle + 1;

  // --- Options --------------------------------------------------------------------------------
  string       hexfile, tracefile, retirefile;
  logic [31:0] tohost;
  int          imode, dmode, irdy, irsp, drdy, drsp, seed, timeout, inject;
  bit          check_cycles, check_rows, use_lockstep;
  int          trace_fd, retire_fd;
  logic [31:0] iseed, dseed;

  logic [31:0] mem [0:2*BANK_WORDS-1];

  initial begin
    if (!$value$plusargs("hex=%s", hexfile)) begin
      $display("TB ERROR: +hex=FILE is required");
      $finish;
    end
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
    iseed = (32'(seed) * 32'h9E37_79B1) | 32'd1;
    dseed = (32'(seed) * 32'h85EB_CA77) ^ 32'hA5A5_0000 | 32'd1;
    check_cycles = ($test$plusargs("cycles") != 0);
    check_rows   = ($test$plusargs("rows") != 0);
    trace_fd = 0; retire_fd = 0;
    if ($value$plusargs("pintrace=%s", tracefile)) trace_fd  = $fopen(tracefile, "w");
    if ($value$plusargs("retire=%s", retirefile))  retire_fd = $fopen(retirefile, "w");
`ifdef VERILATOR
    use_lockstep = ($test$plusargs("nolockstep") == 0);
`else
    use_lockstep = 1'b0;
`endif
  end

  // --- Device under test ----------------------------------------------------------------------
  logic        imem_req_valid, imem_req_ready, imem_rsp_valid, imem_rsp_err;
  logic [31:0] imem_req_addr, imem_rsp_rdata;
  logic        dmem_req_valid, dmem_req_ready, dmem_req_we, dmem_rsp_valid, dmem_rsp_err;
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
`endif

  rvp_core #(
    .RV32E      (RV32E),
    .EXT_M      (EXT_M),
    .MUL_STEP   (MUL_STEP),
    .FETCH_DEPTH(FETCH_DEPTH),
    .RF_RESET   (RF_RESET),
    .RESET_PC   (RESET_PC)
  ) dut (
    .clk_i           (clk),
    .rst_ni          (rst_n),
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
    .rvfi_valid,           .rvfi_order,           .rvfi_insn,      .rvfi_trap,
    .rvfi_halt,            .rvfi_intr,            .rvfi_mode,      .rvfi_ixl,
    .rvfi_rs1_addr,        .rvfi_rs2_addr,        .rvfi_rs1_rdata, .rvfi_rs2_rdata,
    .rvfi_rd_addr,         .rvfi_rd_wdata,        .rvfi_pc_rdata,  .rvfi_pc_wdata,
    .rvfi_mem_addr,        .rvfi_mem_rmask,       .rvfi_mem_wmask, .rvfi_mem_rdata,
    .rvfi_mem_wdata,       .rvfi_mem_fault,       .rvfi_mem_fault_rmask,
    .rvfi_mem_fault_wmask,
`endif
    .irq_ext_i       (1'b0),
    .irq_soft_i      (1'b0),
    .irq_timer_i     (1'b0)
  );

  // --- Memory ---------------------------------------------------------------------------------
  function automatic logic in_ram(input logic [31:0] a);
    in_ram = (a[30:22] == 9'd0);
  endfunction

  function automatic logic [20:0] widx(input logic [31:0] a);
    widx = {a[31], a[21:2]};
  endfunction

  localparam logic [31:0] CONSOLE = 32'h1000_0000;

  logic        ixfer, dxfer, dacc_err;
  logic [31:0] dword, dacc_rdata, dlanes, lane_fill;

  assign ixfer = imem_req_valid && imem_req_ready;
  assign dxfer = dmem_req_valid && dmem_req_ready;

  assign dlanes = {{8{dmem_req_strb[3]}}, {8{dmem_req_strb[2]}},
                   {8{dmem_req_strb[1]}}, {8{dmem_req_strb[0]}}};
  assign dacc_err = !(in_ram(dmem_req_addr) ||
                      (dmem_req_we && (dmem_req_addr[31:2] == CONSOLE[31:2])));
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
    .req_valid_i(imem_req_valid), .req_ready_o(imem_req_ready),
    .acc_rdata_i(in_ram(imem_req_addr) ? mem[widx(imem_req_addr)] : 32'd0),
    .acc_err_i  (!in_ram(imem_req_addr)),
    .rsp_valid_o(imem_rsp_valid), .rsp_rdata_o(imem_rsp_rdata), .rsp_err_o(imem_rsp_err));

  mem_port u_dmem (
    .clk_i(clk), .rst_ni(rst_n), .seed_i(dseed), .mode_i(dmode), .cfg_rdy_i(drdy), .cfg_rsp_i(drsp),
    .req_valid_i(dmem_req_valid), .req_ready_o(dmem_req_ready),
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

  // --- Protocol checkers ----------------------------------------------------------------------
  logic [7:0] iout, dout;

  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32)) u_ichk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(imem_req_valid), .req_ready_i(imem_req_ready),
    .req_payload_i(imem_req_addr), .rsp_valid_i(imem_rsp_valid), .outstanding_o(iout));

  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dchk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(dmem_req_valid), .req_ready_i(dmem_req_ready),
    .req_payload_i({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}),
    .rsp_valid_i(dmem_rsp_valid), .outstanding_o(dout));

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
  bit          done   = 1'b0;       // the program wrote tohost
  logic [31:0] exit_code = 32'd0;
  int          drain = 0;
  longint      retired = 0;

  task automatic finish_run(input string verdict);
    $display("%s cycles=%0d retired=%0d", verdict, cycle, retired);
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
  assign rec_mem = rvfi_valid && ((rvfi_mem_rmask != 0) || (rvfi_mem_wmask != 0) ||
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
        if (retire_fd != 0)
          $fwrite(retire_fd, "%0d %h %h %b x%0d %h %h\n", cycle, rvfi_pc_rdata, rvfi_insn, rvfi_trap,
                  rvfi_rd_addr, rvfi_rd_wdata, rvfi_pc_wdata);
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

  // --- Lockstep with Spike (Verilator only) ---------------------------------------------------
`ifdef VERILATOR
`ifdef RVP_RVFI
  import "DPI-C" context function void ls_init(input string hexfile, input string isa, input int reset_pc);
  import "DPI-C" context function void ls_set_reg(input int idx, input int value);
  import "DPI-C" context function int ls_record(
    input int cyc, input longint order, input int insn, input bit trap, input bit intr,
    input int pc, input int next_pc,
    input int rs1, input int rs1_val, input int rs2, input int rs2_val, input int rd, input int rd_val,
    input int maddr, input int rmask, input int wmask, input int rdata, input int wdata,
    input bit fault, input int frmask, input int fwmask);
  import "DPI-C" context function void ls_finish();

  string isa;
  initial begin
    isa = {"rv32", RV32E ? "e" : "i", EXT_M ? "m" : "", "_zicsr_zifencei"};
    @(posedge rst_n);
    if (use_lockstep) begin
      ls_init(hexfile, isa, RESET_PC);
      // Registers that were never written hold random values; the reference gets the same.
      for (int i = 1; i < (RV32E ? 16 : 32); i++) ls_set_reg(i, dut.u_regfile.reg_q[i]);
    end
  end

  always @(posedge clk) begin
    if (rst_n && rvfi_valid && use_lockstep && !failed) begin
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
          if (check_rows) $display("TB rows needed=%h hit=%h", rows_needed, dut.u_cover.rows_hit);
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

  // --- Pin trace ------------------------------------------------------------------------------
  // Sampled at the end of each cycle, before the clock edge changes anything.
  always @(posedge clk) begin
    if (rst_n && (trace_fd != 0))
      $fwrite(trace_fd, "%b %h %b %h %b %h %h\n", imem_req_valid, imem_req_addr,
              dmem_req_valid, dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata);
  end

endmodule
