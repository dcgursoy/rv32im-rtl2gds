// rvp_full_top: the FULL macro (docs/spec.md section 4.8): the core, the timer block, the
// address decode between them, and the synchronisers for the reset and the external interrupt.
//
// A data request in the 64 KiB region at TIMER_BASE goes to the timer and never appears on the
// pins. At most one request is outstanding, so the responses of the timer and of the pins
// cannot collide and need no order.

module rvp_full_top #(
  parameter int unsigned RV32E       = 0,
  parameter int unsigned EXT_M       = 1,
  parameter int unsigned MUL_STEP    = 8,
  parameter int unsigned FETCH_DEPTH = 3,
  parameter int unsigned RF_RESET    = 0,
  parameter int unsigned BTB_ENTRIES = 0,
  parameter logic [31:0] RESET_PC    = 32'h8000_0000,
  parameter logic [31:0] TIMER_BASE  = 32'h0200_0000
) (
  input  logic        clk_i,
  input  logic        rst_ni,             // reset pad, may be released at any time
  output logic        rst_sync_no,        // the reset the core uses

  input  logic        irq_ext_i,          // asynchronous

  // instruction interface (section 4.3)
  output logic        imem_req_valid_o,
  input  logic        imem_req_ready_i,
  output logic [31:0] imem_req_addr_o,
  input  logic        imem_rsp_valid_i,
  input  logic [31:0] imem_rsp_rdata_i,
  input  logic        imem_rsp_err_i,

  // data interface (section 4.4), without the requests the timer takes
  output logic        dmem_req_valid_o,
  input  logic        dmem_req_ready_i,
  output logic [31:0] dmem_req_addr_o,
  output logic        dmem_req_we_o,
  output logic [3:0]  dmem_req_strb_o,
  output logic [31:0] dmem_req_wdata_o,
  input  logic        dmem_rsp_valid_i,
  input  logic [31:0] dmem_rsp_rdata_i,
  input  logic        dmem_rsp_err_i
`ifdef RVP_RVFI
  ,
  // trace port (section 4.7)
  output logic        rvfi_valid,
  output logic [63:0] rvfi_order,
  output logic [31:0] rvfi_insn,
  output logic        rvfi_trap,
  output logic        rvfi_halt,
  output logic        rvfi_intr,
  output logic [1:0]  rvfi_mode,
  output logic [1:0]  rvfi_ixl,
  output logic [4:0]  rvfi_rs1_addr,
  output logic [4:0]  rvfi_rs2_addr,
  output logic [31:0] rvfi_rs1_rdata,
  output logic [31:0] rvfi_rs2_rdata,
  output logic [4:0]  rvfi_rd_addr,
  output logic [31:0] rvfi_rd_wdata,
  output logic [31:0] rvfi_pc_rdata,
  output logic [31:0] rvfi_pc_wdata,
  output logic [31:0] rvfi_mem_addr,
  output logic [3:0]  rvfi_mem_rmask,
  output logic [3:0]  rvfi_mem_wmask,
  output logic [31:0] rvfi_mem_rdata,
  output logic [31:0] rvfi_mem_wdata,
  output logic        rvfi_mem_fault,
  output logic [3:0]  rvfi_mem_fault_rmask,
  output logic [3:0]  rvfi_mem_fault_wmask,

  output logic [31:0] rvfi_csr_mstatus_rmask,
  output logic [31:0] rvfi_csr_mstatus_wmask,
  output logic [31:0] rvfi_csr_mstatus_rdata,
  output logic [31:0] rvfi_csr_mstatus_wdata,
  output logic [31:0] rvfi_csr_misa_rmask,
  output logic [31:0] rvfi_csr_misa_wmask,
  output logic [31:0] rvfi_csr_misa_rdata,
  output logic [31:0] rvfi_csr_misa_wdata,
  output logic [31:0] rvfi_csr_mie_rmask,
  output logic [31:0] rvfi_csr_mie_wmask,
  output logic [31:0] rvfi_csr_mie_rdata,
  output logic [31:0] rvfi_csr_mie_wdata,
  output logic [31:0] rvfi_csr_mip_rmask,
  output logic [31:0] rvfi_csr_mip_wmask,
  output logic [31:0] rvfi_csr_mip_rdata,
  output logic [31:0] rvfi_csr_mip_wdata,
  output logic [31:0] rvfi_csr_mtvec_rmask,
  output logic [31:0] rvfi_csr_mtvec_wmask,
  output logic [31:0] rvfi_csr_mtvec_rdata,
  output logic [31:0] rvfi_csr_mtvec_wdata,
  output logic [31:0] rvfi_csr_mscratch_rmask,
  output logic [31:0] rvfi_csr_mscratch_wmask,
  output logic [31:0] rvfi_csr_mscratch_rdata,
  output logic [31:0] rvfi_csr_mscratch_wdata,
  output logic [31:0] rvfi_csr_mepc_rmask,
  output logic [31:0] rvfi_csr_mepc_wmask,
  output logic [31:0] rvfi_csr_mepc_rdata,
  output logic [31:0] rvfi_csr_mepc_wdata,
  output logic [31:0] rvfi_csr_mcause_rmask,
  output logic [31:0] rvfi_csr_mcause_wmask,
  output logic [31:0] rvfi_csr_mcause_rdata,
  output logic [31:0] rvfi_csr_mcause_wdata,
  output logic [31:0] rvfi_csr_mtval_rmask,
  output logic [31:0] rvfi_csr_mtval_wmask,
  output logic [31:0] rvfi_csr_mtval_rdata,
  output logic [31:0] rvfi_csr_mtval_wdata,
  output logic [31:0] rvfi_csr_mcountinhibit_rmask,
  output logic [31:0] rvfi_csr_mcountinhibit_wmask,
  output logic [31:0] rvfi_csr_mcountinhibit_rdata,
  output logic [31:0] rvfi_csr_mcountinhibit_wdata,
  output logic [63:0] rvfi_csr_mcycle_rmask,
  output logic [63:0] rvfi_csr_mcycle_wmask,
  output logic [63:0] rvfi_csr_mcycle_rdata,
  output logic [63:0] rvfi_csr_mcycle_wdata,
  output logic [63:0] rvfi_csr_minstret_rmask,
  output logic [63:0] rvfi_csr_minstret_wmask,
  output logic [63:0] rvfi_csr_minstret_rdata,
  output logic [63:0] rvfi_csr_minstret_wdata,

  output logic        rvfi_ext_irq_valid,
  output logic [4:0]  rvfi_ext_irq_cause,
  output logic [31:0] rvfi_ext_irq_mip,
  output logic [31:0] rvfi_ext_mip
`endif
);

  if (TIMER_BASE[15:0] != 16'd0) begin : g_bad_timer_base
    $error("rvp_full_top: TIMER_BASE must have bits 15:0 zero");
  end

  // --- Reset and external interrupt -----------------------------------------------------------
  logic rst_n, irq_ext;

  rvp_rst_sync u_rst_sync (
    .clk_i,
    .rst_pad_ni (rst_ni),
    .rst_sync_no(rst_n)
  );

  assign rst_sync_no = rst_n;

  rvp_sync2 u_irq_sync (
    .clk_i,
    .rst_ni(rst_n),
    .d_i   (irq_ext_i),
    .q_o   (irq_ext)
  );

  // --- Address decode and response merge ------------------------------------------------------
  logic        core_req_valid, core_req_ready, core_rsp_valid, core_rsp_err;
  logic [31:0] core_rsp_rdata;
  logic        sel_timer, tmr_req_valid, tmr_rsp_valid, tmr_rsp_err, irq_timer, irq_soft;
  logic [31:0] tmr_rsp_rdata;

  assign sel_timer        = (dmem_req_addr_o[31:16] == TIMER_BASE[31:16]);
  assign dmem_req_valid_o = core_req_valid && !sel_timer;

  // The core gets the ready of the pins whatever the address is, so that the stall logic does not
  // wait for the compare. The timer takes a request in the same cycle. A request for the timer
  // that finds the pins not ready is remembered and taken in the next cycle.
  logic tmr_wait_q;

  assign core_req_ready = dmem_req_ready_i || tmr_wait_q;
  assign tmr_req_valid  = core_req_valid && sel_timer && core_req_ready;

  always_ff @(posedge clk_i or negedge rst_n) begin
    if (!rst_n) begin
      tmr_wait_q <= 1'b0;
    end else begin
      tmr_wait_q <= core_req_valid && sel_timer && !core_req_ready;
    end
  end

  assign core_rsp_valid = dmem_rsp_valid_i || tmr_rsp_valid;
  assign core_rsp_err   = tmr_rsp_valid ? tmr_rsp_err : dmem_rsp_err_i;
  assign core_rsp_rdata = tmr_rsp_valid ? tmr_rsp_rdata : dmem_rsp_rdata_i;

  rvp_timer u_timer (
    .clk_i,
    .rst_ni      (rst_n),
    .req_valid_i (tmr_req_valid),
    .req_offset_i(dmem_req_addr_o[15:2]),
    .req_we_i    (dmem_req_we_o),
    .req_strb_i  (dmem_req_strb_o),
    .req_wdata_i (dmem_req_wdata_o),
    .rsp_valid_o (tmr_rsp_valid),
    .rsp_rdata_o (tmr_rsp_rdata),
    .rsp_err_o   (tmr_rsp_err),
    .irq_timer_o (irq_timer),
    .irq_soft_o  (irq_soft)
  );

  // --- Core -----------------------------------------------------------------------------------
  rvp_core #(
    .RV32E      (RV32E),
    .EXT_M      (EXT_M),
    .MUL_STEP   (MUL_STEP),
    .FETCH_DEPTH(FETCH_DEPTH),
    .BTB_ENTRIES(BTB_ENTRIES),
    .RF_RESET   (RF_RESET),
    .RESET_PC   (RESET_PC)
  ) u_core (
    .clk_i,
    .rst_ni          (rst_n),
    .imem_req_valid_o,
    .imem_req_ready_i,
    .imem_req_addr_o,
    .imem_rsp_valid_i,
    .imem_rsp_rdata_i,
    .imem_rsp_err_i,
    .dmem_req_valid_o(core_req_valid),
    .dmem_req_ready_i(core_req_ready),
    .dmem_req_addr_o,
    .dmem_req_we_o,
    .dmem_req_strb_o,
    .dmem_req_wdata_o,
    .dmem_rsp_valid_i(core_rsp_valid),
    .dmem_rsp_rdata_i(core_rsp_rdata),
    .dmem_rsp_err_i  (core_rsp_err),
    .irq_ext_i       (irq_ext),
    .irq_soft_i      (irq_soft),
    .irq_timer_i     (irq_timer)
`ifdef RVP_RVFI
    ,
    .rvfi_valid,
    .rvfi_order,
    .rvfi_insn,
    .rvfi_trap,
    .rvfi_halt,
    .rvfi_intr,
    .rvfi_mode,
    .rvfi_ixl,
    .rvfi_rs1_addr,
    .rvfi_rs2_addr,
    .rvfi_rs1_rdata,
    .rvfi_rs2_rdata,
    .rvfi_rd_addr,
    .rvfi_rd_wdata,
    .rvfi_pc_rdata,
    .rvfi_pc_wdata,
    .rvfi_mem_addr,
    .rvfi_mem_rmask,
    .rvfi_mem_wmask,
    .rvfi_mem_rdata,
    .rvfi_mem_wdata,
    .rvfi_mem_fault,
    .rvfi_mem_fault_rmask,
    .rvfi_mem_fault_wmask,
    .rvfi_csr_mstatus_rmask,
    .rvfi_csr_mstatus_wmask,
    .rvfi_csr_mstatus_rdata,
    .rvfi_csr_mstatus_wdata,
    .rvfi_csr_misa_rmask,
    .rvfi_csr_misa_wmask,
    .rvfi_csr_misa_rdata,
    .rvfi_csr_misa_wdata,
    .rvfi_csr_mie_rmask,
    .rvfi_csr_mie_wmask,
    .rvfi_csr_mie_rdata,
    .rvfi_csr_mie_wdata,
    .rvfi_csr_mip_rmask,
    .rvfi_csr_mip_wmask,
    .rvfi_csr_mip_rdata,
    .rvfi_csr_mip_wdata,
    .rvfi_csr_mtvec_rmask,
    .rvfi_csr_mtvec_wmask,
    .rvfi_csr_mtvec_rdata,
    .rvfi_csr_mtvec_wdata,
    .rvfi_csr_mscratch_rmask,
    .rvfi_csr_mscratch_wmask,
    .rvfi_csr_mscratch_rdata,
    .rvfi_csr_mscratch_wdata,
    .rvfi_csr_mepc_rmask,
    .rvfi_csr_mepc_wmask,
    .rvfi_csr_mepc_rdata,
    .rvfi_csr_mepc_wdata,
    .rvfi_csr_mcause_rmask,
    .rvfi_csr_mcause_wmask,
    .rvfi_csr_mcause_rdata,
    .rvfi_csr_mcause_wdata,
    .rvfi_csr_mtval_rmask,
    .rvfi_csr_mtval_wmask,
    .rvfi_csr_mtval_rdata,
    .rvfi_csr_mtval_wdata,
    .rvfi_csr_mcountinhibit_rmask,
    .rvfi_csr_mcountinhibit_wmask,
    .rvfi_csr_mcountinhibit_rdata,
    .rvfi_csr_mcountinhibit_wdata,
    .rvfi_csr_mcycle_rmask,
    .rvfi_csr_mcycle_wmask,
    .rvfi_csr_mcycle_rdata,
    .rvfi_csr_mcycle_wdata,
    .rvfi_csr_minstret_rmask,
    .rvfi_csr_minstret_wmask,
    .rvfi_csr_minstret_rdata,
    .rvfi_csr_minstret_wdata,
    .rvfi_ext_irq_valid,
    .rvfi_ext_irq_cause,
    .rvfi_ext_irq_mip,
    .rvfi_ext_mip
`endif
  );

`ifdef RVP_ASSERT
  always @(posedge clk_i) begin
    if (rst_n) begin
      // One outstanding access in the whole data path: the two sources never answer together.
      a_one_response: assert (!(dmem_rsp_valid_i && tmr_rsp_valid));
      // A request that waits stays (rule P2), so the flag always belongs to a timer request.
      a_tmr_wait:     assert (!tmr_wait_q || (core_req_valid && sel_timer));
    end
  end
`endif

endmodule
