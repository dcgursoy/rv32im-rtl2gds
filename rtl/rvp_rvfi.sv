// rvp_rvfi: observer that drives the RVFI trace port (docs/spec.md section 4.7).
//
// It watches the pipeline and never influences it: every output goes to the trace port only,
// and the module exists only when RVP_RVFI is defined. It keeps its own copies of what a
// record needs beyond the pipeline's own registers (instruction word, operand values, next
// PC, memory transaction), moves them along with the instruction, and joins them in WB with
// what the commit stage does. The record is presented in the cycle the instruction commits.

module rvp_rvfi (
  input  logic            clk_i,
  input  logic            rst_ni,

  // ID to EX: an instruction (or carrier) enters EX at the next clock edge
  input  logic            id_adv_i,
  input  logic [31:0]     id_insn_i,        // the fetched word; 0 when the fetch failed

  // EX to MEM: an instruction leaves EX at the next clock edge
  input  logic            ex_adv_i,
  input  logic [31:2]     ex_pc_i,
  input  logic [4:0]      ex_rs1_i,         // registers it reads, 0 for none
  input  logic [4:0]      ex_rs2_i,
  input  logic [31:0]     ex_rs1_val_i,     // operand values after forwarding
  input  logic [31:0]     ex_rs2_val_i,
  input  logic            ex_taken_i,       // a control transfer that goes to ex_target_i
  input  logic [31:2]     ex_target_i,
  input  logic            ex_req_i,         // its data request is transferred at this edge
  input  logic [31:0]     dmem_req_addr_i,
  input  logic            dmem_req_we_i,
  input  logic [3:0]      dmem_req_strb_i,
  input  logic [31:0]     dmem_req_wdata_i,

  // MEM to WB: an instruction leaves MEM at the next clock edge
  input  logic            mem_adv_i,
  input  logic [31:0]     dmem_rsp_rdata_i,

  // WB: what commits in this cycle
  input  logic            wb_valid_i,
  input  rvp_pkg::class_e wb_cls_i,
  input  logic [4:0]      wb_cause_i,
  input  logic [31:2]     wb_pc_i,
  input  logic            wb_rf_we_i,       // register file write port
  input  logic [4:0]      wb_rf_waddr_i,
  input  logic [31:0]     wb_rf_wdata_i,
  input  logic            wb_flush_i,       // commit flush and its restart address
  input  logic [31:2]     wb_target_i,
  input  rvp_pkg::csr_trace_t csr_old_i,    // CSR values before and after the instruction
  input  rvp_pkg::csr_trace_t csr_new_i,

  output logic            rvfi_valid,
  output logic [63:0]     rvfi_order,
  output logic [31:0]     rvfi_insn,
  output logic            rvfi_trap,
  output logic            rvfi_halt,
  output logic            rvfi_intr,
  output logic [1:0]      rvfi_mode,
  output logic [1:0]      rvfi_ixl,
  output logic [4:0]      rvfi_rs1_addr,
  output logic [4:0]      rvfi_rs2_addr,
  output logic [31:0]     rvfi_rs1_rdata,
  output logic [31:0]     rvfi_rs2_rdata,
  output logic [4:0]      rvfi_rd_addr,
  output logic [31:0]     rvfi_rd_wdata,
  output logic [31:0]     rvfi_pc_rdata,
  output logic [31:0]     rvfi_pc_wdata,
  output logic [31:0]     rvfi_mem_addr,
  output logic [3:0]      rvfi_mem_rmask,
  output logic [3:0]      rvfi_mem_wmask,
  output logic [31:0]     rvfi_mem_rdata,
  output logic [31:0]     rvfi_mem_wdata,
  output logic            rvfi_mem_fault,
  output logic [3:0]      rvfi_mem_fault_rmask,
  output logic [3:0]      rvfi_mem_fault_wmask,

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
);

  // --- Shadow pipeline ------------------------------------------------------------------------
  // What travels from EX onwards. No valid bit: a record is qualified by wb_valid_i.
  typedef struct packed {
    logic [31:0] insn;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [31:0] rs1_val;
    logic [31:0] rs2_val;
    logic [31:2] next_pc;
    logic [31:2] addr;       // word address and lanes of its data request, 0 if it made none
    logic [3:0]  rmask;
    logic [3:0]  wmask;
    logic [31:0] wdata;
  } shadow_t;

  logic [31:0] ex_insn_q;
  logic [31:0] ex_mip_q, mem_mip_q, wb_mip_q;  // mip in the cycle the instruction left ID
  shadow_t     mem_q, wb_q;
  logic [31:0] wb_rdata_q;

  function automatic logic [31:0] lanes(input logic [3:0] mask, input logic [31:0] data);
    lanes = data & {{8{mask[3]}}, {8{mask[2]}}, {8{mask[1]}}, {8{mask[0]}}};
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ex_insn_q  <= '0;
      ex_mip_q   <= '0;
      mem_mip_q  <= '0;
      wb_mip_q   <= '0;
      mem_q      <= '0;
      wb_q       <= '0;
      wb_rdata_q <= '0;
    end else begin
      if (id_adv_i) begin
        ex_insn_q <= id_insn_i;
        ex_mip_q  <= csr_old_i.mip;
      end
      if (ex_adv_i) begin
        mem_mip_q     <= ex_mip_q;
        mem_q.insn    <= ex_insn_q;
        mem_q.rs1     <= ex_rs1_i;
        mem_q.rs2     <= ex_rs2_i;
        mem_q.rs1_val <= ex_rs1_val_i;        // as used by the core: not forced to 0 here for x0
        mem_q.rs2_val <= ex_rs2_val_i;
        mem_q.next_pc <= ex_taken_i ? ex_target_i : ex_pc_i + 30'd1;
        mem_q.addr    <= ex_req_i ? dmem_req_addr_i[31:2] : '0;
        mem_q.rmask   <= (ex_req_i && !dmem_req_we_i) ? dmem_req_strb_i : '0;
        mem_q.wmask   <= (ex_req_i &&  dmem_req_we_i) ? dmem_req_strb_i : '0;
        mem_q.wdata   <= (ex_req_i &&  dmem_req_we_i) ? dmem_req_wdata_i : '0;
      end
      if (mem_adv_i) begin
        wb_mip_q   <= mem_mip_q;
        wb_q       <= mem_q;
        wb_rdata_q <= lanes(mem_q.rmask, dmem_rsp_rdata_i);
      end
    end
  end

  // Address bits 1:0 of a request repeat what the byte lanes say (section 4.4).
  logic unused_addr;
  assign unused_addr = ^dmem_req_addr_i[1:0];

  // --- Commit ---------------------------------------------------------------------------------
  logic trap, access_fault, fetch_fault;

  assign trap         = (wb_cls_i == rvp_pkg::CLS_EXC);
  assign access_fault = trap && ((wb_cause_i == rvp_pkg::CAUSE_LOAD_FAULT) ||
                                 (wb_cause_i == rvp_pkg::CAUSE_STORE_FAULT));
  assign fetch_fault  = trap && (wb_cause_i == rvp_pkg::CAUSE_INSN_FAULT);

  // rvfi_order counts records; rvfi_intr marks the first record after a trap entry of either
  // kind, that is, the first instruction of the handler.
  logic [63:0] order_q;
  logic        intr_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      order_q <= '0;
      intr_q  <= 1'b0;
    end else begin
      if (rvfi_valid) order_q <= order_q + 64'd1;
      if (wb_valid_i) intr_q  <= trap || (wb_cls_i == rvp_pkg::CLS_IRQ);
    end
  end

  // An instruction displaced by an interrupt did not execute and is not reported.
  assign rvfi_valid = wb_valid_i && (wb_cls_i != rvp_pkg::CLS_IRQ);
  assign rvfi_order = order_q;
  assign rvfi_insn  = wb_q.insn;
  assign rvfi_trap  = trap;
  assign rvfi_halt  = 1'b0;
  assign rvfi_intr  = intr_q;
  assign rvfi_mode  = 2'd3;
  assign rvfi_ixl   = 2'd1;

  assign rvfi_rs1_addr  = wb_q.rs1;
  assign rvfi_rs2_addr  = wb_q.rs2;
  assign rvfi_rs1_rdata = wb_q.rs1_val;
  assign rvfi_rs2_rdata = wb_q.rs2_val;
  assign rvfi_rd_addr   = wb_rf_we_i ? wb_rf_waddr_i : 5'd0;
  assign rvfi_rd_wdata  = wb_rf_we_i ? wb_rf_wdata_i : 32'd0;

  assign rvfi_pc_rdata = {wb_pc_i, 2'b00};
  assign rvfi_pc_wdata = {wb_flush_i ? wb_target_i : wb_q.next_pc, 2'b00};

  // A faulting access reports its lanes in the fault masks instead of the memory masks. The
  // data of a faulting store is still shown: it is what the bus was asked to write.
  assign rvfi_mem_addr  = {wb_q.addr, 2'b00};
  assign rvfi_mem_rmask = access_fault ? 4'b0  : wb_q.rmask;
  assign rvfi_mem_wmask = access_fault ? 4'b0  : wb_q.wmask;
  assign rvfi_mem_rdata = access_fault ? 32'b0 : wb_rdata_q;
  assign rvfi_mem_wdata = wb_q.wdata;

  assign rvfi_mem_fault       = access_fault || fetch_fault;
  assign rvfi_mem_fault_rmask = access_fault ? wb_q.rmask : 4'b0;
  assign rvfi_mem_fault_wmask = access_fault ? wb_q.wmask : 4'b0;

  // --- CSR groups: every bit of every group is valid in every record ---------------------------
  assign rvfi_csr_mstatus_rmask = '1;
  assign rvfi_csr_mstatus_wmask = '1;
  assign rvfi_csr_mstatus_rdata = csr_old_i.mstatus;
  assign rvfi_csr_mstatus_wdata = csr_new_i.mstatus;
  assign rvfi_csr_misa_rmask = '1;
  assign rvfi_csr_misa_wmask = '1;
  assign rvfi_csr_misa_rdata = csr_old_i.misa;
  assign rvfi_csr_misa_wdata = csr_new_i.misa;
  assign rvfi_csr_mie_rmask = '1;
  assign rvfi_csr_mie_wmask = '1;
  assign rvfi_csr_mie_rdata = csr_old_i.mie;
  assign rvfi_csr_mie_wdata = csr_new_i.mie;
  assign rvfi_csr_mip_rmask = '1;
  assign rvfi_csr_mip_wmask = '1;
  assign rvfi_csr_mip_rdata = csr_old_i.mip;
  assign rvfi_csr_mip_wdata = csr_new_i.mip;
  assign rvfi_csr_mtvec_rmask = '1;
  assign rvfi_csr_mtvec_wmask = '1;
  assign rvfi_csr_mtvec_rdata = csr_old_i.mtvec;
  assign rvfi_csr_mtvec_wdata = csr_new_i.mtvec;
  assign rvfi_csr_mscratch_rmask = '1;
  assign rvfi_csr_mscratch_wmask = '1;
  assign rvfi_csr_mscratch_rdata = csr_old_i.mscratch;
  assign rvfi_csr_mscratch_wdata = csr_new_i.mscratch;
  assign rvfi_csr_mepc_rmask = '1;
  assign rvfi_csr_mepc_wmask = '1;
  assign rvfi_csr_mepc_rdata = csr_old_i.mepc;
  assign rvfi_csr_mepc_wdata = csr_new_i.mepc;
  assign rvfi_csr_mcause_rmask = '1;
  assign rvfi_csr_mcause_wmask = '1;
  assign rvfi_csr_mcause_rdata = csr_old_i.mcause;
  assign rvfi_csr_mcause_wdata = csr_new_i.mcause;
  assign rvfi_csr_mtval_rmask = '1;
  assign rvfi_csr_mtval_wmask = '1;
  assign rvfi_csr_mtval_rdata = csr_old_i.mtval;
  assign rvfi_csr_mtval_wdata = csr_new_i.mtval;
  assign rvfi_csr_mcountinhibit_rmask = '1;
  assign rvfi_csr_mcountinhibit_wmask = '1;
  assign rvfi_csr_mcountinhibit_rdata = csr_old_i.mcountinhibit;
  assign rvfi_csr_mcountinhibit_wdata = csr_new_i.mcountinhibit;
  assign rvfi_csr_mcycle_rmask = '1;
  assign rvfi_csr_mcycle_wmask = '1;
  assign rvfi_csr_mcycle_rdata = csr_old_i.mcycle;
  assign rvfi_csr_mcycle_wdata = csr_new_i.mcycle;
  assign rvfi_csr_minstret_rmask = '1;
  assign rvfi_csr_minstret_wmask = '1;
  assign rvfi_csr_minstret_rdata = csr_old_i.minstret;
  assign rvfi_csr_minstret_wdata = csr_new_i.minstret;

  // --- Extension signals: interrupts, for the lockstep checker --------------------------------
  assign rvfi_ext_irq_valid = wb_valid_i && (wb_cls_i == rvp_pkg::CLS_IRQ);
  assign rvfi_ext_irq_cause = wb_cause_i;
  assign rvfi_ext_irq_mip   = wb_mip_q;
  assign rvfi_ext_mip       = csr_old_i.mip;

endmodule
