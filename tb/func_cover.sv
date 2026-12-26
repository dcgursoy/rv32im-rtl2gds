// func_cover: hands the state of the pipeline and the RVFI records to tb/func_cover.cc, which
// counts the functional coverage bins (docs/spec.md section 8.5). Bound into rvp_core; read only
// by Verilator, and only in the coverage build (scripts/coverage.py).
//
// +fcov=FILE names the file for the counts. Without it nothing is written.

module func_cover (
  input logic            clk_i,
  input logic            rst_ni,
  input logic            id_valid, id_adv, id_err, load_use, csr_hold,
  input rvp_pkg::class_e id_cls,
  input logic [4:0]      id_cause,
  input logic            ex_valid, ex_adv, ex_wait, ex_md, md_done, ex_taken, ex_misaligned,
  input logic            mem_valid, mem_wait, mem_fault, wb_valid, wb_we,
  input logic            redirect, flush,
  input logic            ireq_wait, irsp_wait, dreq_wait,
  input logic            irq_req,
  input logic [4:0]      irq_cause, ex_cause, mem_cause, wb_cause,
  input logic [2:0]      irq_pend,          // external, timer, software
  input logic [31:0]     id_insn, ex_insn, wb_insn,
  input logic [4:0]      id_rs1, id_rs2, ex_rs1, ex_rs2, mem_rd, wb_rd,
  input rvp_pkg::class_e ex_cls, mem_cls, wb_cls,

  input logic            rec_valid, rec_trap, rec_intr,
  input logic [31:0]     rec_insn, rec_rs1, rec_rs2, rec_pc, rec_next_pc, rec_cause, rec_mstatus,
  input logic            rv32e
);
  import "DPI-C" function void fcov_cycle(input int f, input int id_insn, input int ex_insn, input int wb_insn,
                                          input int regs, input int cls, input int irq);
  import "DPI-C" function void fcov_record(input int insn, input int trap, input int intr, input int cause,
                                           input int rs1_val, input int rs2_val, input int pc, input int next_pc,
                                           input int mie, input int mpie, input int rv32e);
  import "DPI-C" function void fcov_finish(input string file);

  logic id_illegal;
  assign id_illegal = (id_cls == rvp_pkg::CLS_EXC) && (id_cause == rvp_pkg::CAUSE_ILLEGAL);

  // The first signal is bit 0: the order is that of the reads at the top of fcov_cycle.
  logic [23:0] flags;
  assign flags = {irq_req, dreq_wait, irsp_wait, ireq_wait,
                  csr_hold, load_use, flush, redirect,
                  wb_we, wb_valid, mem_fault, mem_wait, mem_valid,
                  ex_misaligned, ex_taken, md_done, ex_md, ex_wait, ex_adv, ex_valid,
                  id_illegal, id_err, id_adv, id_valid};

  always @(posedge clk_i) begin
    if (rst_ni) begin
      fcov_cycle(32'(flags), id_insn, ex_insn, wb_insn, {2'b00, id_rs2, id_rs1, wb_rd, mem_rd, ex_rs2, ex_rs1},
                 {23'd0, wb_cls, mem_cls, ex_cls}, {9'd0, wb_cause, mem_cause, ex_cause, irq_pend, irq_cause});
      if (rec_valid) begin
        fcov_record(rec_insn, 32'(rec_trap), 32'(rec_intr), rec_cause, rec_rs1, rec_rs2, rec_pc, rec_next_pc,
                    32'(rec_mstatus[3]), 32'(rec_mstatus[7]), 32'(rv32e));
      end
    end
  end

  final begin
    string file;
    if ($value$plusargs("fcov=%s", file)) fcov_finish(file);
  end
endmodule

bind rvp_core func_cover u_func_cover (
  .clk_i, .rst_ni,
  .id_valid     (id_valid),
  .id_adv       (id_adv),
  .id_err       (id_err),
  .load_use     (load_use_hold),
  .csr_hold     (csr_hold),
  .id_cls       (id_ctrl.cls),
  .id_cause     (id_cause),
  .ex_valid     (idex_q.valid),
  .ex_adv       (ex_adv),
  .ex_wait      (ex_wait),
  .ex_md        (idex_q.ctrl.md),
  .md_done      (md_done),
  .ex_taken     (ex_ct_taken),
  .ex_misaligned(ex_misaligned),
  .mem_valid    (exmem_q.valid),
  .mem_wait     (mem_wait),
  .mem_fault    (mem_fault),
  .wb_valid     (memwb_q.valid),
  .wb_we        (rf_we),
  .redirect     (redirect),
  .flush        (flush),
  .ireq_wait    (imem_req_valid_o && !imem_req_ready_i),
  .irsp_wait    (!id_valid && (u_fetch.out_q != '0) && !imem_rsp_valid_i),
  .dreq_wait    (dmem_req_valid_o && !dmem_req_ready_i),
  .irq_req      (irq_req),
  .irq_cause    (irq_cause),
  .ex_cause     (idex_q.cause),
  .mem_cause    (exmem_q.cause),
  .wb_cause     (memwb_q.cause),
  .irq_pend     ({u_csr.ip_ext_q && u_csr.ie_ext_q, u_csr.ip_timer_q && u_csr.ie_timer_q, u_csr.ip_soft_q && u_csr.ie_soft_q}),
  .id_insn      (id_insn),
  .ex_insn      (u_rvfi.ex_insn_q),
  .wb_insn      (u_rvfi.wb_q.insn),
  .id_rs1       (id_rs1),
  .id_rs2       (id_rs2),
  .ex_rs1       (idex_q.rs1),
  .ex_rs2       (idex_q.rs2),
  .mem_rd       (exmem_q.rd),
  .wb_rd        (memwb_q.rd),
  .ex_cls       (idex_q.ctrl.cls),
  .mem_cls      (exmem_q.cls),
  .wb_cls       (memwb_q.cls),
  .rec_valid    (rvfi_valid),
  .rec_trap     (rvfi_trap),
  .rec_intr     (rvfi_intr),
  .rec_insn     (rvfi_insn),
  .rec_rs1      (rvfi_rs1_rdata),
  .rec_rs2      (rvfi_rs2_rdata),
  .rec_pc       (rvfi_pc_rdata),
  .rec_next_pc  (rvfi_pc_wdata),
  .rec_cause    (rvfi_csr_mcause_wdata),
  .rec_mstatus  (rvfi_csr_mstatus_rdata),
  .rv32e        (RV32E == 1)
);
