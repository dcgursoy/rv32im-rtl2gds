// rvp_cached_top: the FULL macro with caches and one AXI4 manager port (docs/cache.md).
//
// Only wiring: rvp_full_top as it is, and rvp_cache_sys on its two memory interfaces. The caches use
// the reset of the core, which rst_sync_no also gives to whatever is on the bus.

module rvp_cached_top #(
  parameter int unsigned RV32E       = 0,
  parameter int unsigned EXT_M       = 1,
  parameter int unsigned MUL_STEP    = 8,
  parameter int unsigned FETCH_DEPTH = 3,
  parameter int unsigned RF_RESET    = 0,
  parameter int unsigned BTB_ENTRIES = 0,
  parameter logic [31:0] RESET_PC    = 32'h8000_0000,
  parameter logic [31:0] TIMER_BASE  = 32'h0200_0000,
  parameter int unsigned I_SETS      = 64,
  parameter int unsigned I_WAYS      = 2,
  parameter int unsigned D_SETS      = 64,
  parameter int unsigned D_WAYS      = 2,
  parameter int unsigned LINE_WORDS  = 8
) (
  input  logic        clk_i,
  input  logic        rst_ni,             // reset pad, may be released at any time
  output logic        rst_sync_no,        // the reset everything uses

  input  logic        irq_ext_i,          // asynchronous
  output logic        wb_err_o,           // a line could not be written back; stays 1 until reset

  // AXI4 manager port. No output depends combinationally on an input.
  output logic        axi_arvalid_o,
  input  logic        axi_arready_i,
  output logic        axi_arid_o,
  output logic [31:0] axi_araddr_o,
  output logic [7:0]  axi_arlen_o,
  output logic [2:0]  axi_arsize_o,
  output logic [1:0]  axi_arburst_o,
  output logic [3:0]  axi_arcache_o,
  output logic [2:0]  axi_arprot_o,
  input  logic        axi_rvalid_i,
  output logic        axi_rready_o,
  input  logic        axi_rid_i,
  input  logic [31:0] axi_rdata_i,
  input  logic [1:0]  axi_rresp_i,
  input  logic        axi_rlast_i,
  output logic        axi_awvalid_o,
  input  logic        axi_awready_i,
  output logic        axi_awid_o,
  output logic [31:0] axi_awaddr_o,
  output logic [7:0]  axi_awlen_o,
  output logic [2:0]  axi_awsize_o,
  output logic [1:0]  axi_awburst_o,
  output logic [3:0]  axi_awcache_o,
  output logic [2:0]  axi_awprot_o,
  output logic        axi_wvalid_o,
  input  logic        axi_wready_i,
  output logic [31:0] axi_wdata_o,
  output logic [3:0]  axi_wstrb_o,
  output logic        axi_wlast_o,
  input  logic        axi_bvalid_i,
  output logic        axi_bready_o,
  input  logic        axi_bid_i,
  input  logic [1:0]  axi_bresp_i
);

  logic        imem_req_valid, imem_req_ready, imem_rsp_valid, imem_rsp_err;
  logic [31:0] imem_req_addr, imem_rsp_rdata;
  logic        dmem_req_valid, dmem_req_ready, dmem_req_we, dmem_rsp_valid, dmem_rsp_err;
  logic [31:0] dmem_req_addr, dmem_req_wdata, dmem_rsp_rdata;
  logic [3:0]  dmem_req_strb;

  rvp_full_top #(
    .RV32E      (RV32E),
    .EXT_M      (EXT_M),
    .MUL_STEP   (MUL_STEP),
    .FETCH_DEPTH(FETCH_DEPTH),
    .RF_RESET   (RF_RESET),
    .BTB_ENTRIES(BTB_ENTRIES),
    .RESET_PC   (RESET_PC),
    .TIMER_BASE (TIMER_BASE)
  ) u_full (
    .clk_i,
    .rst_ni,
    .rst_sync_no,
    .irq_ext_i,
    .imem_req_valid_o(imem_req_valid),
    .imem_req_ready_i(imem_req_ready),
    .imem_req_addr_o(imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid),
    .imem_rsp_rdata_i(imem_rsp_rdata),
    .imem_rsp_err_i(imem_rsp_err),
    .dmem_req_valid_o(dmem_req_valid),
    .dmem_req_ready_i(dmem_req_ready),
    .dmem_req_addr_o(dmem_req_addr),
    .dmem_req_we_o(dmem_req_we),
    .dmem_req_strb_o(dmem_req_strb),
    .dmem_req_wdata_o(dmem_req_wdata),
    .dmem_rsp_valid_i(dmem_rsp_valid),
    .dmem_rsp_rdata_i(dmem_rsp_rdata),
    .dmem_rsp_err_i(dmem_rsp_err)
`ifdef RVP_RVFI
    ,                                     // read by the testbench inside u_full
    .rvfi_valid(), .rvfi_order(), .rvfi_insn(), .rvfi_trap(),
    .rvfi_halt(), .rvfi_intr(), .rvfi_mode(), .rvfi_ixl(),
    .rvfi_rs1_addr(), .rvfi_rs2_addr(), .rvfi_rs1_rdata(), .rvfi_rs2_rdata(),
    .rvfi_rd_addr(), .rvfi_rd_wdata(), .rvfi_pc_rdata(), .rvfi_pc_wdata(),
    .rvfi_mem_addr(), .rvfi_mem_rmask(), .rvfi_mem_wmask(), .rvfi_mem_rdata(),
    .rvfi_mem_wdata(), .rvfi_mem_fault(), .rvfi_mem_fault_rmask(), .rvfi_mem_fault_wmask(),
    .rvfi_csr_mstatus_rmask(), .rvfi_csr_mstatus_wmask(), .rvfi_csr_mstatus_rdata(), .rvfi_csr_mstatus_wdata(),
    .rvfi_csr_misa_rmask(), .rvfi_csr_misa_wmask(), .rvfi_csr_misa_rdata(), .rvfi_csr_misa_wdata(),
    .rvfi_csr_mie_rmask(), .rvfi_csr_mie_wmask(), .rvfi_csr_mie_rdata(), .rvfi_csr_mie_wdata(),
    .rvfi_csr_mip_rmask(), .rvfi_csr_mip_wmask(), .rvfi_csr_mip_rdata(), .rvfi_csr_mip_wdata(),
    .rvfi_csr_mtvec_rmask(), .rvfi_csr_mtvec_wmask(), .rvfi_csr_mtvec_rdata(), .rvfi_csr_mtvec_wdata(),
    .rvfi_csr_mscratch_rmask(), .rvfi_csr_mscratch_wmask(), .rvfi_csr_mscratch_rdata(), .rvfi_csr_mscratch_wdata(),
    .rvfi_csr_mepc_rmask(), .rvfi_csr_mepc_wmask(), .rvfi_csr_mepc_rdata(), .rvfi_csr_mepc_wdata(),
    .rvfi_csr_mcause_rmask(), .rvfi_csr_mcause_wmask(), .rvfi_csr_mcause_rdata(), .rvfi_csr_mcause_wdata(),
    .rvfi_csr_mtval_rmask(), .rvfi_csr_mtval_wmask(), .rvfi_csr_mtval_rdata(), .rvfi_csr_mtval_wdata(),
    .rvfi_csr_mcountinhibit_rmask(), .rvfi_csr_mcountinhibit_wmask(), .rvfi_csr_mcountinhibit_rdata(), .rvfi_csr_mcountinhibit_wdata(),
    .rvfi_csr_mcycle_rmask(), .rvfi_csr_mcycle_wmask(), .rvfi_csr_mcycle_rdata(), .rvfi_csr_mcycle_wdata(),
    .rvfi_csr_minstret_rmask(), .rvfi_csr_minstret_wmask(), .rvfi_csr_minstret_rdata(), .rvfi_csr_minstret_wdata(),
    .rvfi_ext_irq_valid(), .rvfi_ext_irq_cause(), .rvfi_ext_irq_mip(), .rvfi_ext_mip()
`endif
  );

  rvp_cache_sys #(
    .I_SETS    (I_SETS),
    .I_WAYS    (I_WAYS),
    .D_SETS    (D_SETS),
    .D_WAYS    (D_WAYS),
    .LINE_WORDS(LINE_WORDS)
  ) u_cache (
    .clk_i,
    .rst_ni(rst_sync_no),
    .imem_req_valid_i(imem_req_valid),
    .imem_req_ready_o(imem_req_ready),
    .imem_req_addr_i(imem_req_addr),
    .imem_rsp_valid_o(imem_rsp_valid),
    .imem_rsp_rdata_o(imem_rsp_rdata),
    .imem_rsp_err_o(imem_rsp_err),
    .dmem_req_valid_i(dmem_req_valid),
    .dmem_req_ready_o(dmem_req_ready),
    .dmem_req_addr_i(dmem_req_addr),
    .dmem_req_we_i(dmem_req_we),
    .dmem_req_strb_i(dmem_req_strb),
    .dmem_req_wdata_i(dmem_req_wdata),
    .dmem_rsp_valid_o(dmem_rsp_valid),
    .dmem_rsp_rdata_o(dmem_rsp_rdata),
    .dmem_rsp_err_o(dmem_rsp_err),
    .wb_err_o,
    .axi_arvalid_o,
    .axi_arready_i,
    .axi_arid_o,
    .axi_araddr_o,
    .axi_arlen_o,
    .axi_arsize_o,
    .axi_arburst_o,
    .axi_arcache_o,
    .axi_arprot_o,
    .axi_rvalid_i,
    .axi_rready_o,
    .axi_rid_i,
    .axi_rdata_i,
    .axi_rresp_i,
    .axi_rlast_i,
    .axi_awvalid_o,
    .axi_awready_i,
    .axi_awid_o,
    .axi_awaddr_o,
    .axi_awlen_o,
    .axi_awsize_o,
    .axi_awburst_o,
    .axi_awcache_o,
    .axi_awprot_o,
    .axi_wvalid_o,
    .axi_wready_i,
    .axi_wdata_o,
    .axi_wstrb_o,
    .axi_wlast_o,
    .axi_bvalid_i,
    .axi_bready_o,
    .axi_bid_i,
    .axi_bresp_i
  );

endmodule
