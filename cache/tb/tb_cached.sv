// tb_cached: the FULL macro with its caches on an AXI4 memory, in lockstep with Spike (docs/cache.md section 8).
//
// The programs, the address map, the plusargs and the verdict lines are those of tb/tb_top.sv, so the
// same programs run on both. The parts that are the same are taken from there: the comparison with
// Spike and the interrupt stimulus. For Verilator only.
//
// More plusargs: +mode=0|1 +lat=N  timing of the bus memory (cache/tb/axi_mem.sv)
//                +mon=N            look at the lines stored in the caches in every n-th cycle (default 997)
//                +stats            print what the caches did

module tb_cached;
  parameter int unsigned FETCH_DEPTH = 3;
  parameter int unsigned MUL_STEP    = 8;
  parameter int unsigned BTB_ENTRIES = 0;
  parameter int unsigned I_SETS      = 64;
  parameter int unsigned I_WAYS      = 2;
  parameter int unsigned D_SETS      = 64;
  parameter int unsigned D_WAYS      = 2;
  parameter int unsigned LINE_WORDS  = 8;
  parameter logic [31:0] RESET_PC    = 32'h8000_0000;
  parameter logic [31:0] TIMER_BASE  = 32'h0200_0000;
  localparam bit          RV32E    = 1'b0;
  localparam bit          EXT_M    = 1'b1;
  localparam bit          TOP      = 1'b1;
  localparam int unsigned LINE_B   = 4 * LINE_WORDS;

  // --- Clock, reset and options -------------------------------------------------------------------
  logic clk = 1'b0, rst_pad_n = 1'b1, rst_n;
  int   cycle = 0;
  always #5 clk = !clk;
  initial begin
    #1 rst_pad_n = 1'b0;
    repeat (4) @(posedge clk);
    #1 rst_pad_n = 1'b1;
  end
  always @(posedge clk) if (rst_n) cycle <= cycle + 1;

  string       hexfile;
  logic [31:0] tohost, iseed;
  int          mode = 0, lat = 1, seed = 1, timeout = 2000000, inject = -1, mon_every = 997;
  bit          use_lockstep, irq_random, stats, mon_fail = 1'b0, mon_last = 1'b0;
  bit          wberr;                               // memory refuses the first line: wb_err_o has to rise, and the run ends there
  logic [31:0] gold [0:2*(1<<20)-1];               // what the program has stored, word by word

  initial begin
    if (!$value$plusargs("hex=%s", hexfile)) begin
      $display("TB ERROR: +hex=FILE is required");
      $finish;
    end
    if ($test$plusargs("zeroram") != 0) for (int i = 0; i < 2 * (1 << 20); i++) u_mem.mem[i] = 32'd0;
    $readmemh(hexfile, u_mem.mem);
    for (int i = 0; i < 2 * (1 << 20); i++) gold[i] = u_mem.mem[i];
    if (!$value$plusargs("tohost=%h", tohost)) tohost = 32'hFFFF_FFFC;
    void'($value$plusargs("mode=%d", mode));
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("timeout=%d", timeout));
    void'($value$plusargs("inject=%d", inject));
    void'($value$plusargs("mon=%d", mon_every));
    iseed        = (32'(seed) * 32'h9E37_79B1) | 32'd1;
    irq_random   = ($test$plusargs("irqrand") != 0);
    use_lockstep = ($test$plusargs("nolockstep") == 0);
    stats        = ($test$plusargs("stats") != 0);
    wberr        = ($test$plusargs("wberr") != 0);
  end

  // --- Device under test and its bus ----------------------------------------------------------------
  logic        irq_ext, irq_timer, irq_soft, wb_err;
  logic        arvalid, arready, arid, rvalid, rready, rid, rlast, awvalid, awready, awid, wvalid, wready, wlast,
               bvalid, bready, bid;
  logic [31:0] araddr, rdata, awaddr, wdata;
  logic [7:0]  arlen, awlen;
  logic [2:0]  arsize, arprot, awsize, awprot;
  logic [1:0]  arburst, awburst, rresp, bresp;
  logic [3:0]  arcache, awcache, wstrb;

  rvp_cached_top #(.MUL_STEP(MUL_STEP), .FETCH_DEPTH(FETCH_DEPTH), .BTB_ENTRIES(BTB_ENTRIES), .RESET_PC(RESET_PC), .TIMER_BASE(TIMER_BASE), .I_SETS(I_SETS), .I_WAYS(I_WAYS), .D_SETS(D_SETS), .D_WAYS(D_WAYS), .LINE_WORDS(LINE_WORDS)) dut (
    .clk_i(clk), .rst_ni(rst_pad_n), .rst_sync_no(rst_n), .irq_ext_i(irq_ext), .wb_err_o(wb_err),
    .axi_arvalid_o(arvalid), .axi_arready_i(arready), .axi_arid_o(arid), .axi_araddr_o(araddr), .axi_arlen_o(arlen),
    .axi_arsize_o(arsize), .axi_arburst_o(arburst), .axi_arcache_o(arcache), .axi_arprot_o(arprot),
    .axi_rvalid_i(rvalid), .axi_rready_o(rready), .axi_rid_i(rid), .axi_rdata_i(rdata), .axi_rresp_i(rresp), .axi_rlast_i(rlast),
    .axi_awvalid_o(awvalid), .axi_awready_i(awready), .axi_awid_o(awid), .axi_awaddr_o(awaddr), .axi_awlen_o(awlen),
    .axi_awsize_o(awsize), .axi_awburst_o(awburst), .axi_awcache_o(awcache), .axi_awprot_o(awprot),
    .axi_wvalid_o(wvalid), .axi_wready_i(wready), .axi_wdata_o(wdata), .axi_wstrb_o(wstrb), .axi_wlast_o(wlast),
    .axi_bvalid_i(bvalid), .axi_bready_o(bready), .axi_bid_i(bid), .axi_bresp_i(bresp));

  logic        dev_valid;
  logic [31:0] dev_addr, dev_data;
  axi_mem u_mem (
    .clk_i(clk), .rst_ni(rst_n), .mode_i(mode), .lat_i(lat), .seed_i(iseed), .fail_write_i(wberr),
    .arvalid_i(arvalid), .arid_i(arid), .arready_o(arready), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize), .arburst_i(arburst),
    .rvalid_o(rvalid), .rid_o(rid), .rlast_o(rlast), .rready_i(rready), .rdata_o(rdata), .rresp_o(rresp),
    .awvalid_i(awvalid), .awid_i(awid), .awready_o(awready), .awaddr_i(awaddr), .awlen_i(awlen),
    .wvalid_i(wvalid), .wlast_i(wlast), .wready_o(wready), .wdata_i(wdata), .wstrb_i(wstrb),
    .bvalid_o(bvalid), .bid_o(bid), .bready_i(bready), .bresp_o(bresp),
    .dev_valid_o(dev_valid), .dev_addr_o(dev_addr), .dev_data_o(dev_data));

  axi_checker #(.LINE_WORDS(LINE_WORDS)) u_axi (
    .clk_i(clk), .rst_ni(rst_n),
    .arvalid_i(arvalid), .arready_i(arready), .arid_i(arid), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize),
    .arburst_i(arburst), .arcache_i(arcache), .arprot_i(arprot),
    .rvalid_i(rvalid), .rready_i(rready), .rid_i(rid), .rdata_i(rdata), .rresp_i(rresp), .rlast_i(rlast),
    .awvalid_i(awvalid), .awready_i(awready), .awid_i(awid), .awaddr_i(awaddr), .awlen_i(awlen), .awsize_i(awsize),
    .awburst_i(awburst), .awcache_i(awcache), .awprot_i(awprot),
    .wvalid_i(wvalid), .wready_i(wready), .wdata_i(wdata), .wstrb_i(wstrb), .wlast_i(wlast),
    .bvalid_i(bvalid), .bready_i(bready), .bid_i(bid), .bresp_i(bresp));

  logic         rvfi_valid;
  assign rvfi_valid = dut.u_full.rvfi_valid;
  logic [63:0]  rvfi_order;
  assign rvfi_order = dut.u_full.rvfi_order;
  logic [31:0]  rvfi_insn;
  assign rvfi_insn = dut.u_full.rvfi_insn;
  logic         rvfi_trap;
  assign rvfi_trap = dut.u_full.rvfi_trap;
  logic         rvfi_intr;
  assign rvfi_intr = dut.u_full.rvfi_intr;
  logic [4:0]   rvfi_rs1_addr;
  assign rvfi_rs1_addr = dut.u_full.rvfi_rs1_addr;
  logic [4:0]   rvfi_rs2_addr;
  assign rvfi_rs2_addr = dut.u_full.rvfi_rs2_addr;
  logic [31:0]  rvfi_rs1_rdata;
  assign rvfi_rs1_rdata = dut.u_full.rvfi_rs1_rdata;
  logic [31:0]  rvfi_rs2_rdata;
  assign rvfi_rs2_rdata = dut.u_full.rvfi_rs2_rdata;
  logic [4:0]   rvfi_rd_addr;
  assign rvfi_rd_addr = dut.u_full.rvfi_rd_addr;
  logic [31:0]  rvfi_rd_wdata;
  assign rvfi_rd_wdata = dut.u_full.rvfi_rd_wdata;
  logic [31:0]  rvfi_pc_rdata;
  assign rvfi_pc_rdata = dut.u_full.rvfi_pc_rdata;
  logic [31:0]  rvfi_pc_wdata;
  assign rvfi_pc_wdata = dut.u_full.rvfi_pc_wdata;
  logic [31:0]  rvfi_mem_addr;
  assign rvfi_mem_addr = dut.u_full.rvfi_mem_addr;
  logic [3:0]   rvfi_mem_rmask;
  assign rvfi_mem_rmask = dut.u_full.rvfi_mem_rmask;
  logic [3:0]   rvfi_mem_wmask;
  assign rvfi_mem_wmask = dut.u_full.rvfi_mem_wmask;
  logic [31:0]  rvfi_mem_rdata;
  assign rvfi_mem_rdata = dut.u_full.rvfi_mem_rdata;
  logic [31:0]  rvfi_mem_wdata;
  assign rvfi_mem_wdata = dut.u_full.rvfi_mem_wdata;
  logic         rvfi_mem_fault;
  assign rvfi_mem_fault = dut.u_full.rvfi_mem_fault;
  logic [3:0]   rvfi_mem_fault_rmask;
  assign rvfi_mem_fault_rmask = dut.u_full.rvfi_mem_fault_rmask;
  logic [3:0]   rvfi_mem_fault_wmask;
  assign rvfi_mem_fault_wmask = dut.u_full.rvfi_mem_fault_wmask;
  logic [31:0]  rvfi_csr_mstatus_rdata;
  assign rvfi_csr_mstatus_rdata = dut.u_full.rvfi_csr_mstatus_rdata;
  logic [31:0]  rvfi_csr_mstatus_wdata;
  assign rvfi_csr_mstatus_wdata = dut.u_full.rvfi_csr_mstatus_wdata;
  logic [31:0]  rvfi_csr_misa_rdata;
  assign rvfi_csr_misa_rdata = dut.u_full.rvfi_csr_misa_rdata;
  logic [31:0]  rvfi_csr_misa_wdata;
  assign rvfi_csr_misa_wdata = dut.u_full.rvfi_csr_misa_wdata;
  logic [31:0]  rvfi_csr_mie_rdata;
  assign rvfi_csr_mie_rdata = dut.u_full.rvfi_csr_mie_rdata;
  logic [31:0]  rvfi_csr_mie_wdata;
  assign rvfi_csr_mie_wdata = dut.u_full.rvfi_csr_mie_wdata;
  logic [31:0]  rvfi_csr_mip_rdata;
  assign rvfi_csr_mip_rdata = dut.u_full.rvfi_csr_mip_rdata;
  logic [31:0]  rvfi_csr_mip_wdata;
  assign rvfi_csr_mip_wdata = dut.u_full.rvfi_csr_mip_wdata;
  logic [31:0]  rvfi_csr_mtvec_rdata;
  assign rvfi_csr_mtvec_rdata = dut.u_full.rvfi_csr_mtvec_rdata;
  logic [31:0]  rvfi_csr_mtvec_wdata;
  assign rvfi_csr_mtvec_wdata = dut.u_full.rvfi_csr_mtvec_wdata;
  logic [31:0]  rvfi_csr_mscratch_rdata;
  assign rvfi_csr_mscratch_rdata = dut.u_full.rvfi_csr_mscratch_rdata;
  logic [31:0]  rvfi_csr_mscratch_wdata;
  assign rvfi_csr_mscratch_wdata = dut.u_full.rvfi_csr_mscratch_wdata;
  logic [31:0]  rvfi_csr_mepc_rdata;
  assign rvfi_csr_mepc_rdata = dut.u_full.rvfi_csr_mepc_rdata;
  logic [31:0]  rvfi_csr_mepc_wdata;
  assign rvfi_csr_mepc_wdata = dut.u_full.rvfi_csr_mepc_wdata;
  logic [31:0]  rvfi_csr_mcause_rdata;
  assign rvfi_csr_mcause_rdata = dut.u_full.rvfi_csr_mcause_rdata;
  logic [31:0]  rvfi_csr_mcause_wdata;
  assign rvfi_csr_mcause_wdata = dut.u_full.rvfi_csr_mcause_wdata;
  logic [31:0]  rvfi_csr_mtval_rdata;
  assign rvfi_csr_mtval_rdata = dut.u_full.rvfi_csr_mtval_rdata;
  logic [31:0]  rvfi_csr_mtval_wdata;
  assign rvfi_csr_mtval_wdata = dut.u_full.rvfi_csr_mtval_wdata;
  logic [63:0]  rvfi_csr_mcycle_rdata;
  assign rvfi_csr_mcycle_rdata = dut.u_full.rvfi_csr_mcycle_rdata;
  logic [63:0]  rvfi_csr_mcycle_wdata;
  assign rvfi_csr_mcycle_wdata = dut.u_full.rvfi_csr_mcycle_wdata;
  logic [63:0]  rvfi_csr_minstret_rdata;
  assign rvfi_csr_minstret_rdata = dut.u_full.rvfi_csr_minstret_rdata;
  logic [63:0]  rvfi_csr_minstret_wdata;
  assign rvfi_csr_minstret_wdata = dut.u_full.rvfi_csr_minstret_wdata;
  logic         rvfi_ext_irq_valid;
  assign rvfi_ext_irq_valid = dut.u_full.rvfi_ext_irq_valid;
  logic [4:0]   rvfi_ext_irq_cause;
  assign rvfi_ext_irq_cause = dut.u_full.rvfi_ext_irq_cause;
  logic [31:0]  rvfi_ext_irq_mip;
  assign rvfi_ext_irq_mip = dut.u_full.rvfi_ext_irq_mip;
  logic [31:0] dut_reg [1:31];
  for (genvar i = 1; i < 32; i++) begin : g_reg
    assign dut_reg[i] = dut.u_full.u_core.u_regfile.reg_q[i];
  end

  localparam logic [31:0] CONSOLE = 32'h1000_0000;
  localparam logic [31:0] IRQ_SET = 32'h1000_0004;
  localparam logic [31:0] IRQ_CLR = 32'h1000_0008;
  localparam logic [31:0] IRQ_AT0 = 32'h1000_0010;
  localparam logic [31:0] IRQ_AT1 = 32'h1000_0014;
  always @(posedge clk) if (rst_n && dev_valid && (dev_addr[31:2] == CONSOLE[31:2])) $write("%c", dev_data[7:0]);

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
  assign dev_bits = {dev_data[11], dev_data[7], dev_data[3]};
  assign dev_we   = dev_valid;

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
            if (rvfi_valid) rnd_wait[i] <= rnd_wait[i] - 1;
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
      if (dev_we && (dev_addr[31:2] == IRQ_SET[31:2])) lvl_n = lvl_n | dev_bits;
      if (dev_we && (dev_addr[31:2] == IRQ_CLR[31:2])) begin
        lvl_n = lvl_n & ~dev_bits;
        for (int k = 0; k < 2; k++) if ((at_src[k] & dev_bits) != 0) at_on[k] <= 1'b0;
        for (int i = 0; i < 3; i++) if (dev_bits[i]) rnd_wait[i] <= 40 + int'((irnd >> (5 * i)) & 32'h7F);
      end
      for (int k = 0; k < 2; k++) begin
        if (dev_we && (dev_addr[31:2] == (k == 0 ? IRQ_AT0[31:2] : IRQ_AT1[31:2]))) begin
          at_src[k] <= dev_bits;
          at_dly[k] <= dev_data[23:16];
          at_len[k] <= dev_data[31:24];
          at_on[k]  <= 1'b1;
          at_up[k]  <= 1'b0;
          if (dev_data[23:16] == 8'd0) begin
            lvl_n     = lvl_n | dev_bits;
            at_up[k] <= 1'b1;
            at_on[k] <= (dev_data[31:24] != 8'd0);
          end
        end
      end
      lvl <= lvl_n;
    end
  end


  // --- Checkers -------------------------------------------------------------------------------------
  logic [7:0] iout, dout;
  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32)) u_ichk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(dut.imem_req_valid && powered), .req_ready_i(dut.imem_req_ready && powered),
    .req_payload_i(dut.imem_req_addr), .rsp_valid_i(dut.imem_rsp_valid && powered), .outstanding_o(iout));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dchk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(dut.dmem_req_valid && powered), .req_ready_i(dut.dmem_req_ready && powered),
    .req_payload_i({dut.dmem_req_addr, dut.dmem_req_we, dut.dmem_req_strb, dut.dmem_req_wdata}),
    .rsp_valid_i(dut.dmem_rsp_valid && powered), .outstanding_o(dout));
  once_checker u_once (
    .clk_i(clk), .rst_ni(rst_n),
    .i_take_i(dut.imem_req_valid && dut.imem_req_ready), .i_addr_i(dut.imem_req_addr), .i_rsp_i(dut.imem_rsp_valid),
    .d_take_i(dut.dmem_req_valid && dut.dmem_req_ready), .d_we_i(dut.dmem_req_we), .d_addr_i(dut.dmem_req_addr), .d_strb_i(dut.dmem_req_strb), .d_wdata_i(dut.dmem_req_wdata), .d_rsp_i(dut.dmem_rsp_valid),
    .ar_take_i(arvalid && arready), .arid_i(arid), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize),
    .aw_take_i(awvalid && awready), .awaddr_i(awaddr), .awlen_i(awlen), .awsize_i(awsize),
    .w_take_i(wvalid && wready), .wlast_i(wlast), .wdata_i(wdata), .wstrb_i(wstrb));

  logic powered = 1'b0;                              // see tb/tb_top.sv
  always @(posedge clk) powered <= 1'b1;

`define CSYS dut.u_cache
`define CMEM u_mem
`include "cache_monitor.svh"

  // --- Memory as the program sees it, and the end of the test -----------------------------------------
  bit          failed = 1'b0, done = 1'b0, told = 1'b0, aw_isline = 1'b0;
  int          wb_due = 0;                         // counts the cycles since the refusal; wb_err_o rises in the second
  logic [31:0] exit_code = 32'd0;
  int          drain = 0, interrupts = 0;
  longint      retired = 0;
  logic        dxfer, p_we;
  logic [31:0] p_addr, p_wdata, p_mask;
  assign dxfer = dut.dmem_req_valid && dut.dmem_req_ready;

  always @(posedge clk) if (rst_n) begin
    if (dut.dmem_rsp_valid && !dut.dmem_rsp_err && u_mem.in_ram(p_addr)) begin
      if (p_we) gold[mon_widx(p_addr)] = (gold[mon_widx(p_addr)] & ~p_mask) | (p_wdata & p_mask);
      else if (((dut.dmem_rsp_rdata ^ gold[mon_widx(p_addr)]) & p_mask) != 32'd0) begin
        $display("TB memory: load from %h returned %h, the program stored %h", p_addr, dut.dmem_rsp_rdata & p_mask, gold[mon_widx(p_addr)] & p_mask);
        failed = 1'b1;
      end
    end
    if (dxfer) begin
      p_we    = dut.dmem_req_we;
      p_addr  = dut.dmem_req_addr;
      p_wdata = dut.dmem_req_wdata;
      p_mask  = {{8{dut.dmem_req_strb[3]}}, {8{dut.dmem_req_strb[2]}}, {8{dut.dmem_req_strb[1]}}, {8{dut.dmem_req_strb[0]}}};
    end
    if (!done && dxfer && dut.dmem_req_we && (dut.dmem_req_addr == tohost) && (dut.dmem_req_wdata != 0)) begin
      done      <= 1'b1;
      exit_code <= dut.dmem_req_wdata;
    end
    if (done) drain <= drain + 1;
    if (rvfi_valid) retired <= retired + 1;
    if (rvfi_ext_irq_valid) interrupts <= interrupts + 1;
    if (wberr) begin
      if (wb_err != (wb_due == 2)) begin
        $display("TB wb_err_o is %b, %0d cycles after the refusal", wb_err, wb_due);
        failed = 1'b1;
      end
      if (wb_due == 2) told = 1'b1;                // the program must not go on: it may have lost data
      if (wb_due == 1) wb_due = 2;
      if (awvalid && awready) aw_isline = (awlen != 8'd0);
      if (bvalid && bready && bresp[1] && aw_isline && (wb_due == 0)) wb_due = 1;
    end else if (wb_err) begin
      $display("TB a line could not be written back");
      failed = 1'b1;
    end
  end

  // At the end every word the program stored is in memory, or in a dirty line of the data cache.
  logic [31:0] final_mem [0:2*(1<<20)-1];
  logic [31:0] dc_word [0:D_WAYS-1][0:D_SETS*LINE_WORDS-1];
  for (genvar v = 0; v < D_WAYS; v++) begin : g_word
    always_comb for (int i = 0; i < D_SETS * LINE_WORDS; i++) dc_word[v][i] = dut.u_cache.u_dcache.g_way[v].u_data.mem[i];
  end
  task automatic check_memory();
    int wrong;
    wrong = 0;
    for (int i = 0; i < 2 * (1 << 20); i++) final_mem[i] = u_mem.mem[i];
    for (int v = 0; v < D_WAYS; v++) for (int s = 0; s < D_SETS; s++) if (mon_ddir[v][s])
      for (int k = 0; k < LINE_WORDS; k++) final_mem[mon_widx(mon_dtag[v][s] + 32'(4 * k))] = dc_word[v][s * LINE_WORDS + k];
    for (int i = 0; i < 2 * (1 << 20); i++) if (final_mem[i] !== gold[i]) begin
      if (wrong < 4) $display("TB memory: word %h is %h at the end, the program stored %h", i, final_mem[i], gold[i]);
      wrong++;
    end
    if (wrong != 0) failed = 1'b1;
  endtask

  task automatic finish_run(input string verdict);
    $display("%s cycles=%0d retired=%0d interrupts=%0d", verdict, cycle, retired, interrupts);
    $finish;
  endtask

  always @(negedge clk) if (rst_n) begin
    if (failed || mon_fail) finish_run("TB FAIL checker");
    else if (told) finish_run("TB PASS");
    else if (cycle >= timeout) finish_run("TB FAIL timeout");
    else if (done && wberr) finish_run("TB FAIL no line was refused");
    // the store that ends the test has been answered, and no line is on its way to memory
    // and the lines have been looked at once more
    else if (done && (drain >= 8) && !mon_last) mon_last = 1'b1;
    else if (done && (drain >= 8) && !mon_out && (dout == 8'd0)) begin
      check_memory();
      if (failed) finish_run("TB FAIL checker");
      else if (exit_code == 32'd1) begin
        if (stats) print_stats();
        if (use_lockstep) ls_finish();
        finish_run("TB PASS");
      end else begin
        $display("TB program reported failure, code %0d", exit_code >> 1);
        finish_run("TB FAIL program");
      end
    end
  end

  // --- What the caches did ----------------------------------------------------------------------------
  // The timed section of a benchmark lies between its first two reads of mcycle, and only that counts. For a program
  // that does not read it the whole run counts.
  longint n_cyc, n_ins, i_req, i_miss, i_unc, i_clean, i_wait, d_load, d_store, d_lmiss, d_smiss, d_unc, d_wb, d_cln, d_first, d_wait, d_rest, d_busy;
  bit     counting = 1'b1;
  int     n_reads = 0;
  task automatic clear_stats();
    n_cyc = 0; n_ins = 0; i_req = 0; i_miss = 0; i_unc = 0; i_clean = 0; i_wait = 0; d_load = 0; d_store = 0; d_lmiss = 0; d_smiss = 0;
    d_unc = 0; d_wb = 0; d_cln = 0; d_first = 0; d_wait = 0; d_rest = 0; d_busy = 0;
  endtask
  initial clear_stats();
`define IC dut.u_cache.u_icache
`define DC dut.u_cache.u_dcache
  always @(posedge clk) if (rst_n) begin
    if (rvfi_valid && !rvfi_trap && (rvfi_insn[31:20] == 12'hB00) && (rvfi_insn[6:0] == 7'h73)) begin
      if (n_reads == 0) clear_stats();
      if (n_reads == 1) counting = 1'b0;
      n_reads++;
    end
    if (counting) begin
      n_cyc++;
      if (rvfi_valid) n_ins++;
      if (`IC.take) i_req++;
      if (`IC.miss_start && `IC.s1_addr_q[31]) i_miss++;
      if (`IC.miss_start && !`IC.s1_addr_q[31]) i_unc++;
      if (int'(`IC.state_q) == 1) i_clean++;                                    // waiting for the data cache
      if (`IC.s1_valid_q && !`IC.rsp_valid_o) i_wait++;
      if (`DC.take && !`DC.req_we_i) d_load++;
      if (`DC.take && `DC.req_we_i) d_store++;
      if (`DC.go && !`DC.s1_cln_q && `DC.s1_addr_q[31] && !`DC.s1_we_q) d_lmiss++;
      if (`DC.go && !`DC.s1_cln_q && `DC.s1_addr_q[31] && `DC.s1_we_q) d_smiss++;
      if (`DC.go && !`DC.s1_addr_q[31]) d_unc++;
      if (`DC.go && `DC.evict_q && !`DC.s1_cln_q) d_wb++;
      if (`DC.go && `DC.s1_cln_q) d_cln++;
      if ((int'(`DC.state_q) == 1) && `DC.inv_ack_i) d_first++;                 // first store to a clean line
      if (`DC.s1_valid_q && !`DC.s1_cln_q && !`DC.s1_done) d_wait++;            // the core waits for an answer
      if ((int'(`DC.state_q) == 4) && !`DC.s1_valid_q && `DC.req_valid_i) d_rest++;  // a request waits for the rest of a line
      if ((int'(`DC.state_q) == 2) && !`DC.go) d_busy++;                        // a miss waits for the write unit
    end
  end
  task automatic print_stats();
    $display("STATS cycles=%0d instructions=%0d fetches=%0d imiss=%0d iunc=%0d iclean=%0d iwait=%0d", n_cyc, n_ins, i_req, i_miss, i_unc, i_clean, i_wait);
    $display("STATS loads=%0d stores=%0d lmiss=%0d smiss=%0d dunc=%0d wb=%0d cleans=%0d first=%0d dwait=%0d drest=%0d dbusy=%0d",
             d_load, d_store, d_lmiss, d_smiss, d_unc, d_wb, d_cln, d_first, d_wait, d_rest, d_busy);
    mon_report(1'b0);
  endtask

// --- Lockstep with Spike (as in tb/tb_top.sv) ---------------------------------------------------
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

endmodule
