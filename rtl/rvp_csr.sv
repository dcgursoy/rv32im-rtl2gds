// rvp_csr: control and status registers, trap entry and return, interrupt request
// (docs/spec.md sections 3.2 to 3.4 and 5.12).
//
// Everything here is read and written by the instruction in WB only, one per cycle, so there
// is no hazard to resolve. The one other reader is ID, which looks at the interrupt request.
// The decoder has already rejected addresses that do not exist and writes to read-only ones,
// so an address without a case below is a register that reads 0 and ignores writes.

module rvp_csr #(
  parameter bit RV32E = 1'b0,
  parameter bit EXT_M = 1'b1
) (
  input  logic             clk_i,
  input  logic             rst_ni,

  // interrupt inputs, level (section 4.5)
  input  logic             irq_ext_i,
  input  logic             irq_soft_i,
  input  logic             irq_timer_i,

  // the instruction in WB
  input  logic             wb_valid_i,
  input  rvp_pkg::class_e  wb_cls_i,
  input  logic [31:2]      wb_pc_i,
  input  logic [31:0]      wb_result_i,     // CSR instruction: the operand; carrier: mtval
  input  logic [4:0]       wb_cause_i,      // carriers
  input  rvp_pkg::csr_acc_t wb_csr_i,       // CSR instructions
  output logic [31:0]      csr_rdata_o,     // the value before the instruction

  output logic [31:2]      mtvec_o,
  output logic [31:2]      mepc_o,

  // interrupt request, a function of registers only
  output logic             irq_req_o,
  output logic [4:0]       irq_cause_o
`ifdef RVP_RVFI
  ,
  output rvp_pkg::csr_trace_t trace_old_o,  // values before and after the instruction in WB
  output rvp_pkg::csr_trace_t trace_new_o
`endif
);

  // --- State ----------------------------------------------------------------------------------
  logic        mie_q, mie_d, mpie_q, mpie_d;                      // mstatus.MIE and MPIE
  logic        ie_ext_q, ie_ext_d, ie_soft_q, ie_soft_d, ie_timer_q, ie_timer_d;    // mie
  logic        ip_ext_q, ip_soft_q, ip_timer_q;                   // mip: the registered inputs
  logic [31:2] mtvec_q, mtvec_d, mepc_q, mepc_d;
  logic [31:0] mscratch_q, mscratch_d, mtval_q, mtval_d;
  logic        mcause_irq_q, mcause_irq_d;
  logic [4:0]  mcause_code_q, mcause_code_d;
  logic        stop_cy_q, stop_cy_d, stop_ir_q, stop_ir_d;        // mcountinhibit
  logic [63:0] mcycle_q, mcycle_d, minstret_q, minstret_d;

  // --- Interrupt request (section 5.12, step 1) -----------------------------------------------
  logic pend_ext, pend_soft, pend_timer;

  assign pend_ext   = ip_ext_q   && ie_ext_q;
  assign pend_soft  = ip_soft_q  && ie_soft_q;
  assign pend_timer = ip_timer_q && ie_timer_q;
  assign irq_req_o  = mie_q && (pend_ext || pend_soft || pend_timer);

  always_comb begin
    if (pend_ext) begin
      irq_cause_o = rvp_pkg::CAUSE_IRQ_EXT;
    end else if (pend_soft) begin
      irq_cause_o = rvp_pkg::CAUSE_IRQ_SOFT;
    end else begin
      irq_cause_o = rvp_pkg::CAUSE_IRQ_TIMER;
    end
  end

  // --- Read -----------------------------------------------------------------------------------
  logic [31:0] mstatus, misa, mie, mip, mcause, mcountinhibit;

  assign mstatus       = {19'd0, 2'b11, 3'd0, mpie_q, 3'd0, mie_q, 3'd0};
  assign misa          = {2'b01, 17'd0, EXT_M, 3'd0, !RV32E, 3'd0, RV32E, 4'd0};
  assign mie           = {20'd0, ie_ext_q, 3'd0, ie_timer_q, 3'd0, ie_soft_q, 3'd0};
  assign mip           = {20'd0, ip_ext_q, 3'd0, ip_timer_q, 3'd0, ip_soft_q, 3'd0};
  assign mcause        = {mcause_irq_q, 26'd0, mcause_code_q};
  assign mcountinhibit = {29'd0, stop_ir_q, 1'b0, stop_cy_q};

  always_comb begin
    case (wb_csr_i.addr)
      rvp_pkg::CSR_MSTATUS:       csr_rdata_o = mstatus;
      rvp_pkg::CSR_MISA:          csr_rdata_o = misa;
      rvp_pkg::CSR_MIE:           csr_rdata_o = mie;
      rvp_pkg::CSR_MTVEC:         csr_rdata_o = {mtvec_q, 2'b00};
      rvp_pkg::CSR_MCOUNTINHIBIT: csr_rdata_o = mcountinhibit;
      rvp_pkg::CSR_MSCRATCH:      csr_rdata_o = mscratch_q;
      rvp_pkg::CSR_MEPC:          csr_rdata_o = {mepc_q, 2'b00};
      rvp_pkg::CSR_MCAUSE:        csr_rdata_o = mcause;
      rvp_pkg::CSR_MTVAL:         csr_rdata_o = mtval_q;
      rvp_pkg::CSR_MIP:           csr_rdata_o = mip;
      rvp_pkg::CSR_MCYCLE:        csr_rdata_o = mcycle_q[31:0];
      rvp_pkg::CSR_MCYCLEH:       csr_rdata_o = mcycle_q[63:32];
      rvp_pkg::CSR_MINSTRET:      csr_rdata_o = minstret_q[31:0];
      rvp_pkg::CSR_MINSTRETH:     csr_rdata_o = minstret_q[63:32];
      rvp_pkg::CSR_MIMPID:        csr_rdata_o = 32'd1;
      default:                    csr_rdata_o = 32'd0;
    endcase
  end

  // --- What the instruction in WB does --------------------------------------------------------
  logic        csr_we, trap, trap_irq, mret, retire;
  logic [31:0] csr_wdata;

  assign csr_we   = wb_valid_i && (wb_cls_i == rvp_pkg::CLS_CSR) &&
                    (wb_csr_i.op != rvp_pkg::CSR_READ);
  assign trap_irq = (wb_cls_i == rvp_pkg::CLS_IRQ);
  assign trap     = wb_valid_i && (trap_irq || (wb_cls_i == rvp_pkg::CLS_EXC));
  assign mret     = wb_valid_i && (wb_cls_i == rvp_pkg::CLS_MRET);
  assign retire   = wb_valid_i && !trap;

  always_comb begin
    case (wb_csr_i.op)
      rvp_pkg::CSR_SET:   csr_wdata = csr_rdata_o | wb_result_i;
      rvp_pkg::CSR_CLEAR: csr_wdata = csr_rdata_o & ~wb_result_i;
      default:            csr_wdata = wb_result_i;
    endcase
  end

  // mtval at trap entry (sections 3.3 and 5.1)
  logic [31:0] trap_val;

  always_comb begin
    if (trap_irq || (wb_cause_i == rvp_pkg::CAUSE_ECALL_M)) begin
      trap_val = 32'd0;
    end else if ((wb_cause_i == rvp_pkg::CAUSE_INSN_FAULT) ||
                 (wb_cause_i == rvp_pkg::CAUSE_BREAKPOINT)) begin
      trap_val = {wb_pc_i, 2'b00};
    end else begin
      trap_val = wb_result_i;
    end
  end

  // --- Next state -----------------------------------------------------------------------------
  // A CSR write, a trap entry and MRET are different instructions, so at most one of the
  // branches below changes anything. The counters also run on their own; a write to either
  // half of a counter replaces its increment (section 3.2). The inhibit bits act with the
  // value they had before the instruction.
  always_comb begin
    mie_d         = mie_q;
    mpie_d        = mpie_q;
    ie_ext_d      = ie_ext_q;
    ie_soft_d     = ie_soft_q;
    ie_timer_d    = ie_timer_q;
    mtvec_d       = mtvec_q;
    mepc_d        = mepc_q;
    mscratch_d    = mscratch_q;
    mtval_d       = mtval_q;
    mcause_irq_d  = mcause_irq_q;
    mcause_code_d = mcause_code_q;
    stop_cy_d     = stop_cy_q;
    stop_ir_d     = stop_ir_q;
    mcycle_d      = stop_cy_q ? mcycle_q : mcycle_q + 64'd1;
    minstret_d    = (retire && !stop_ir_q) ? minstret_q + 64'd1 : minstret_q;

    if (trap) begin
      mie_d         = 1'b0;
      mpie_d        = mie_q;
      mepc_d        = wb_pc_i;
      mtval_d       = trap_val;
      mcause_irq_d  = trap_irq;
      mcause_code_d = wb_cause_i;
    end else if (mret) begin
      mie_d  = mpie_q;
      mpie_d = 1'b1;
    end else if (csr_we) begin
      case (wb_csr_i.addr)
        rvp_pkg::CSR_MSTATUS: begin
          mie_d  = csr_wdata[3];
          mpie_d = csr_wdata[7];
        end
        rvp_pkg::CSR_MIE: begin
          ie_ext_d   = csr_wdata[11];
          ie_timer_d = csr_wdata[7];
          ie_soft_d  = csr_wdata[3];
        end
        rvp_pkg::CSR_MTVEC:    mtvec_d    = csr_wdata[31:2];
        rvp_pkg::CSR_MSCRATCH: mscratch_d = csr_wdata;
        rvp_pkg::CSR_MEPC:     mepc_d     = csr_wdata[31:2];
        rvp_pkg::CSR_MTVAL:    mtval_d    = csr_wdata;
        rvp_pkg::CSR_MCAUSE: begin
          mcause_irq_d  = csr_wdata[31];
          mcause_code_d = csr_wdata[4:0];
        end
        rvp_pkg::CSR_MCOUNTINHIBIT: begin
          stop_cy_d = csr_wdata[0];
          stop_ir_d = csr_wdata[2];
        end
        rvp_pkg::CSR_MCYCLE:    mcycle_d   = {mcycle_q[63:32], csr_wdata};
        rvp_pkg::CSR_MCYCLEH:   mcycle_d   = {csr_wdata, mcycle_q[31:0]};
        rvp_pkg::CSR_MINSTRET:  minstret_d = {minstret_q[63:32], csr_wdata};
        rvp_pkg::CSR_MINSTRETH: minstret_d = {csr_wdata, minstret_q[31:0]};
        default: ;                          // writes ignored
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mie_q         <= 1'b0;
      mpie_q        <= 1'b0;
      ie_ext_q      <= 1'b0;
      ie_soft_q     <= 1'b0;
      ie_timer_q    <= 1'b0;
      ip_ext_q      <= 1'b0;
      ip_soft_q     <= 1'b0;
      ip_timer_q    <= 1'b0;
      mtvec_q       <= '0;
      mepc_q        <= '0;
      mscratch_q    <= '0;
      mtval_q       <= '0;
      mcause_irq_q  <= 1'b0;
      mcause_code_q <= '0;
      stop_cy_q     <= 1'b0;
      stop_ir_q     <= 1'b0;
      mcycle_q      <= '0;
      minstret_q    <= '0;
    end else begin
      mie_q         <= mie_d;
      mpie_q        <= mpie_d;
      ie_ext_q      <= ie_ext_d;
      ie_soft_q     <= ie_soft_d;
      ie_timer_q    <= ie_timer_d;
      ip_ext_q      <= irq_ext_i;
      ip_soft_q     <= irq_soft_i;
      ip_timer_q    <= irq_timer_i;
      mtvec_q       <= mtvec_d;
      mepc_q        <= mepc_d;
      mscratch_q    <= mscratch_d;
      mtval_q       <= mtval_d;
      mcause_irq_q  <= mcause_irq_d;
      mcause_code_q <= mcause_code_d;
      stop_cy_q     <= stop_cy_d;
      stop_ir_q     <= stop_ir_d;
      mcycle_q      <= mcycle_d;
      minstret_q    <= minstret_d;
    end
  end

  assign mtvec_o = mtvec_q;
  assign mepc_o  = mepc_q;

`ifdef RVP_RVFI
  // --- Trace (section 4.7) --------------------------------------------------------------------
  // The counters also change between instructions; a record shows only what its instruction did
  // to them, which is nothing unless it wrote them. mip follows the inputs and is no
  // instruction's doing either.
  logic wr_mcycle, wr_minstret;

  assign wr_mcycle   = csr_we && ((wb_csr_i.addr == rvp_pkg::CSR_MCYCLE) ||
                                  (wb_csr_i.addr == rvp_pkg::CSR_MCYCLEH));
  assign wr_minstret = csr_we && ((wb_csr_i.addr == rvp_pkg::CSR_MINSTRET) ||
                                  (wb_csr_i.addr == rvp_pkg::CSR_MINSTRETH));

  always_comb begin
    trace_old_o.mstatus       = mstatus;
    trace_old_o.misa          = misa;
    trace_old_o.mie           = mie;
    trace_old_o.mip           = mip;
    trace_old_o.mtvec         = {mtvec_q, 2'b00};
    trace_old_o.mscratch      = mscratch_q;
    trace_old_o.mepc          = {mepc_q, 2'b00};
    trace_old_o.mcause        = mcause;
    trace_old_o.mtval         = mtval_q;
    trace_old_o.mcountinhibit = mcountinhibit;
    trace_old_o.mcycle        = mcycle_q;
    trace_old_o.minstret      = minstret_q;

    trace_new_o.mstatus       = {19'd0, 2'b11, 3'd0, mpie_d, 3'd0, mie_d, 3'd0};
    trace_new_o.misa          = misa;
    trace_new_o.mie           = {20'd0, ie_ext_d, 3'd0, ie_timer_d, 3'd0, ie_soft_d, 3'd0};
    trace_new_o.mip           = mip;
    trace_new_o.mtvec         = {mtvec_d, 2'b00};
    trace_new_o.mscratch      = mscratch_d;
    trace_new_o.mepc          = {mepc_d, 2'b00};
    trace_new_o.mcause        = {mcause_irq_d, 26'd0, mcause_code_d};
    trace_new_o.mtval         = mtval_d;
    trace_new_o.mcountinhibit = {29'd0, stop_ir_d, 1'b0, stop_cy_d};
    trace_new_o.mcycle        = wr_mcycle   ? mcycle_d   : mcycle_q;
    trace_new_o.minstret      = wr_minstret ? minstret_d : minstret_q;
  end
`endif

endmodule
