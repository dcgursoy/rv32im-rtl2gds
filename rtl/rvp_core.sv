// rvp_core: the five-stage pipeline (docs/spec.md sections 4 and 5).
//
// Stage registers, forwarding, and the stall and flush control of section 5.8. The names
// follow that section: mem_wait, ex_wait, id_wait, redirect, flush. The stages appear in the
// order WB, MEM, EX, ID, so that a signal is declared before the younger stage that uses it.
//
// The commit model of section 5.2 is what keeps the control small:
//   - WB is the only stage that changes architectural state.
//   - The data request, made in EX, is the only action before WB, and rule S1 allows it only
//     when no older instruction can still flush.
//   - Everything else is speculative and is discarded by clearing valid bits.
//
// A carrier is an instruction that has lost every action and only takes a trap when it
// reaches WB. Wherever an instruction becomes a carrier its rd is set to 0, so "writes
// register r" is simply rd == r with r not x0, here and in the forwarding conditions.
//
// PCs are kept as word addresses, bits 31:2.

module rvp_core #(
  parameter int unsigned RV32E       = 0,
  parameter int unsigned EXT_M       = 1,
  parameter int unsigned MUL_STEP    = 8,
  parameter int unsigned FETCH_DEPTH = 3,
  parameter int unsigned RF_RESET    = 0,
  parameter int unsigned BTB_ENTRIES = 0,
  parameter logic [31:0] RESET_PC    = 32'h8000_0000
) (
  // clock and reset (section 4.1)
  input  logic        clk_i,
  input  logic        rst_ni,

  // instruction interface (section 4.3)
  output logic        imem_req_valid_o,
  input  logic        imem_req_ready_i,
  output logic [31:0] imem_req_addr_o,
  input  logic        imem_rsp_valid_i,
  input  logic [31:0] imem_rsp_rdata_i,
  input  logic        imem_rsp_err_i,

  // data interface (section 4.4)
  output logic        dmem_req_valid_o,
  input  logic        dmem_req_ready_i,
  output logic [31:0] dmem_req_addr_o,
  output logic        dmem_req_we_o,
  output logic [3:0]  dmem_req_strb_o,
  output logic [31:0] dmem_req_wdata_o,
  input  logic        dmem_rsp_valid_i,
  input  logic [31:0] dmem_rsp_rdata_i,
  input  logic        dmem_rsp_err_i,

  // interrupt inputs (section 4.5)
  input  logic        irq_ext_i,
  input  logic        irq_soft_i,
  input  logic        irq_timer_i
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

  // --- Parameter checks (section 2) -----------------------------------------------------------
  // The switches are integers and not single bits, so that a value such as 2 arrives here and is
  // not cut down to a legal one on the way.
  if (RV32E > 1) begin : g_bad_rv32e
    $error("rvp_core: RV32E must be 0 or 1");
  end
  if (EXT_M > 1) begin : g_bad_ext_m
    $error("rvp_core: EXT_M must be 0 or 1");
  end
  if (RF_RESET > 1) begin : g_bad_rf_reset
    $error("rvp_core: RF_RESET must be 0 or 1");
  end
  if (FETCH_DEPTH < 1 || FETCH_DEPTH > 3) begin : g_bad_fetch_depth
    $error("rvp_core: FETCH_DEPTH must be 1, 2 or 3");
  end
  if (RESET_PC[1:0] != 2'b00) begin : g_bad_reset_pc
    $error("rvp_core: RESET_PC must have bits 1:0 zero");
  end
  if ((BTB_ENTRIES != 0) && (FETCH_DEPTH != 3)) begin : g_bad_btb
    $error("rvp_core: BTB_ENTRIES other than 0 needs a FETCH_DEPTH of 3");
  end
  // MUL_STEP is ignored without the multiply/divide unit.
  if ((EXT_M == 1) && (MUL_STEP != 1) && (MUL_STEP != 2) && (MUL_STEP != 4) && (MUL_STEP != 8) &&
      (MUL_STEP != 16) && (MUL_STEP != 32)) begin : g_bad_mul_step
    $error("rvp_core: MUL_STEP must be 1, 2, 4, 8, 16 or 32");
  end

  // --- Pipeline registers (section 5.1) -------------------------------------------------------
  typedef struct packed {
    logic            valid;       // 0 is a bubble
    logic [31:2]     pc;
    rvp_pkg::ctrl_t  ctrl;
    logic [4:0]      rd;          // 0 when no register is written
    logic [4:0]      rs1;         // 0 when the operand is not read
    logic [4:0]      rs2;
    logic [31:0]     op1;         // register values read in ID, or captured during a wait
    logic [31:0]     op2;
    logic [31:0]     imm;         // for a branch or JAL the target, for a cause 2 carrier the
                                  // instruction word
    logic [4:0]      cause;       // carriers only
    rvp_pkg::csr_acc_t csr;       // CSR instructions only
  } idex_t;

  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;      // ALU, mul/div or link value; data address; mtval of a carrier
    logic [4:0]      cause;
    logic [2:0]      funct3;      // loads: size and sign; address bits 1:0 are result[1:0]
    rvp_pkg::csr_acc_t csr;
  } exmem_t;

  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;      // as in EX/MEM, with the load data for a load
    logic [4:0]      cause;
    rvp_pkg::csr_acc_t csr;
  } memwb_t;

  idex_t  idex_q,  idex_d;
  exmem_t exmem_q, exmem_d;
  memwb_t memwb_q, memwb_d;

  // --- Helpers --------------------------------------------------------------------------------
  // Flush-class instructions commit alone and restart fetch from WB (section 5.2).
  function automatic logic is_flush_class(input rvp_pkg::class_e cls);
    is_flush_class = (cls == rvp_pkg::CLS_FENCEI) || (cls == rvp_pkg::CLS_MRET) ||
                     (cls == rvp_pkg::CLS_EXC)    || (cls == rvp_pkg::CLS_IRQ);
  endfunction

  function automatic logic is_mem_class(input rvp_pkg::class_e cls);
    is_mem_class = (cls == rvp_pkg::CLS_LOAD) || (cls == rvp_pkg::CLS_STORE);
  endfunction

  // --- CSR unit, traps and interrupt request (sections 3.2 to 3.4 and 5.12) --------------------
  logic        irq_req;         // an interrupt is requested (section 5.12, step 1)
  logic [4:0]  irq_cause;       // its cause, taken along by the carrier
  logic [31:2] csr_mtvec;       // trap vector, mtvec.BASE
  logic [31:2] csr_mepc;        // MRET target
  logic [31:0] csr_rdata;       // old value of the CSR that the instruction in WB reads
`ifdef RVP_RVFI
  rvp_pkg::csr_trace_t csr_trace_old, csr_trace_new;
`endif

  rvp_csr #(
    .RV32E(RV32E == 1),
    .EXT_M(EXT_M == 1)
  ) u_csr (
    .clk_i,
    .rst_ni,
    .irq_ext_i,
    .irq_soft_i,
    .irq_timer_i,
    .wb_valid_i (memwb_q.valid),
    .wb_cls_i   (memwb_q.cls),
    .wb_pc_i    (memwb_q.pc),
    .wb_result_i(memwb_q.result),
    .wb_cause_i (memwb_q.cause),
    .wb_csr_i   (memwb_q.csr),
    .csr_rdata_o(csr_rdata),
    .mtvec_o    (csr_mtvec),
    .mepc_o     (csr_mepc),
    .irq_req_o  (irq_req),
    .irq_cause_o(irq_cause)
`ifdef RVP_RVFI
    ,
    .trace_old_o(csr_trace_old),
    .trace_new_o(csr_trace_new)
`endif
  );

  // --- WB: commit (section 5.7) ---------------------------------------------------------------
  // WB never stalls. A flush-class instruction squashes everything younger in the cycle it is
  // here and restarts fetch; both signals are functions of registers only.
  logic        flush;
  logic [31:2] flush_target;

  assign flush = memwb_q.valid && is_flush_class(memwb_q.cls);

  always_comb begin
    if (memwb_q.cls == rvp_pkg::CLS_FENCEI) begin
      flush_target = memwb_q.pc + 30'd1;
    end else if (memwb_q.cls == rvp_pkg::CLS_MRET) begin
      flush_target = csr_mepc;
    end else begin
      flush_target = csr_mtvec;
    end
  end

  // Register write. Carriers, stores, FENCE.I and MRET arrive with rd = 0. A CSR instruction
  // writes the old CSR value; that value goes to the write port only, never to the bypass.
  logic        rf_we;
  logic [31:0] rf_wdata;

  assign rf_we    = memwb_q.valid && (memwb_q.rd != 5'd0) && !is_flush_class(memwb_q.cls);
  assign rf_wdata = (memwb_q.cls == rvp_pkg::CLS_CSR) ? csr_rdata : memwb_q.result;

  // --- MEM: data response (section 5.6) -------------------------------------------------------
  // A load or store is in MEM only after its request was transferred, so its class says that
  // a response is due.
  logic mem_pending, mem_wait, mem_fault;

  assign mem_pending = exmem_q.valid && is_mem_class(exmem_q.cls);
  assign mem_wait    = mem_pending && !dmem_rsp_valid_i;
  assign mem_fault   = mem_pending && dmem_rsp_valid_i && dmem_rsp_err_i;

  // Load data: select the addressed byte or halfword, then extend. funct3[2] is "unsigned".
  logic [7:0]  load_byte;
  logic [15:0] load_half;
  logic [31:0] load_data;

  always_comb begin
    case (exmem_q.result[1:0])
      2'd0:    load_byte = dmem_rsp_rdata_i[7:0];
      2'd1:    load_byte = dmem_rsp_rdata_i[15:8];
      2'd2:    load_byte = dmem_rsp_rdata_i[23:16];
      default: load_byte = dmem_rsp_rdata_i[31:24];
    endcase
    load_half = exmem_q.result[1] ? dmem_rsp_rdata_i[31:16] : dmem_rsp_rdata_i[15:0];

    case (exmem_q.funct3[1:0])
      rvp_pkg::SZ_BYTE: load_data = {{24{!exmem_q.funct3[2] && load_byte[7]}}, load_byte};
      rvp_pkg::SZ_HALF: load_data = {{16{!exmem_q.funct3[2] && load_half[15]}}, load_half};
      default:          load_data = dmem_rsp_rdata_i;
    endcase
  end

  always_comb begin
    memwb_d.valid  = exmem_q.valid;
    memwb_d.pc     = exmem_q.pc;
    memwb_d.cls    = exmem_q.cls;
    memwb_d.rd     = exmem_q.rd;
    memwb_d.result = exmem_q.result;
    memwb_d.cause  = exmem_q.cause;
    memwb_d.csr    = exmem_q.csr;

    if (mem_fault) begin
      // Access fault: the instruction becomes a carrier; the result keeps the data address.
      memwb_d.cls = rvp_pkg::CLS_EXC;
      memwb_d.rd  = 5'd0;
      if (exmem_q.cls == rvp_pkg::CLS_LOAD) begin
        memwb_d.cause = rvp_pkg::CAUSE_LOAD_FAULT;
      end else begin
        memwb_d.cause = rvp_pkg::CAUSE_STORE_FAULT;
      end
    end else if (exmem_q.cls == rvp_pkg::CLS_LOAD) begin
      memwb_d.result = load_data;
    end

    // A waiting instruction sends a bubble on; a commit flush squashes whatever is in MEM.
    if (mem_wait || flush) memwb_d.valid = 1'b0;
  end

  // --- EX: operands (section 5.9) -------------------------------------------------------------
  // Both forwarding sources are registers, and so are the selects: the register numbers were
  // compared while the instruction was in ID. That is possible because stalls are rigid. When it
  // enters EX, the instruction ahead of it enters MEM and the one before that enters WB; from
  // its second cycle in EX on it uses the operands it has captured. A load in MEM is never the
  // source: the load-use hold keeps its consumer in ID until it is in WB.
  logic fwd1_mem_q, fwd1_wb_q, fwd2_mem_q, fwd2_wb_q;

  logic [31:0] ex_rs1_val, ex_rs2_val;

  always_comb begin
    if (fwd1_mem_q) begin
      ex_rs1_val = exmem_q.result;
    end else if (fwd1_wb_q) begin
      ex_rs1_val = memwb_q.result;
    end else begin
      ex_rs1_val = idex_q.op1;
    end

    if (fwd2_mem_q) begin
      ex_rs2_val = exmem_q.result;
    end else if (fwd2_wb_q) begin
      ex_rs2_val = memwb_q.result;
    end else begin
      ex_rs2_val = idex_q.op2;
    end
  end

  // --- EX: ALU (section 5.5) ------------------------------------------------------------------
  // The ALU also computes the link value pc + 4, and rs1 + imm for a load or store, which goes
  // into the result; the request does not use it. An exception carrier from ID selects x0 + imm,
  // which passes the instruction word in imm on to the result. The result of an interrupt carrier
  // means nothing.
  logic [31:0] alu_a, alu_b, alu_result;

  assign alu_a = (idex_q.ctrl.opa_sel == rvp_pkg::OPA_PC) ? {idex_q.pc, 2'b00} : ex_rs1_val;

  always_comb begin
    case (idex_q.ctrl.opb_sel)
      rvp_pkg::OPB_RS2: alu_b = ex_rs2_val;
      rvp_pkg::OPB_IMM: alu_b = idex_q.imm;
      default:          alu_b = 32'd4;
    endcase
  end

  rvp_alu u_alu (
    .op_i    (idex_q.ctrl.alu_op),
    .a_i     (alu_a),
    .b_i     (alu_b),
    .result_o(alu_result)
  );

  // --- EX: multiply/divide (section 5.11) -----------------------------------------------------
  // md_done is 1 in the last cycle a mul/div instruction needs in EX; md_result is valid then.
  logic        md_done;
  logic [31:0] md_result;
  logic        ex_wait, ex_adv;  // wait condition and advance rule of EX, section 5.8 below

  if (EXT_M == 1) begin : g_muldiv
    rvp_muldiv #(
      .MUL_STEP(MUL_STEP)
    ) u_muldiv (
      .clk_i,
      .rst_ni,
      .valid_i (idex_q.valid && idex_q.ctrl.md),
      .op_i    (idex_q.ctrl.funct3),
      .a_i     (ex_rs1_val),
      .b_i     (ex_rs2_val),
      .adv_i   (ex_adv),
      .flush_i (flush),
      .done_o  (md_done),
      .result_o(md_result)
    );
  end else begin : g_no_muldiv
    assign md_done   = 1'b1;
    assign md_result = 32'd0;
  end

  // --- EX: control transfers (section 5.5) ----------------------------------------------------
  logic ex_eq, ex_lt, ex_ltu, ex_cond;

  assign ex_eq  = (ex_rs1_val == ex_rs2_val);
  assign ex_lt  = ($signed(ex_rs1_val) < $signed(ex_rs2_val));
  assign ex_ltu = (ex_rs1_val < ex_rs2_val);

  always_comb begin
    case (idex_q.ctrl.funct3)
      rvp_pkg::BR_EQ:  ex_cond = ex_eq;
      rvp_pkg::BR_NE:  ex_cond = !ex_eq;
      rvp_pkg::BR_LT:  ex_cond = ex_lt;
      rvp_pkg::BR_GE:  ex_cond = !ex_lt;
      rvp_pkg::BR_LTU: ex_cond = ex_ltu;
      rvp_pkg::BR_GEU: ex_cond = !ex_ltu;
      default:         ex_cond = 1'b0;
    endcase
  end

  // The second adder: rs1 + imm, the data address of a load or store and, with bit 0 cleared, the
  // target of JALR. It has no operand multiplexer and does not subtract, so the way to the data
  // interface and through its ready input into the stall is shorter than through the ALU.
  logic [31:0] ex_addr;

  assign ex_addr = ex_rs1_val + idex_q.imm;

  // Target. pc + imm of a branch or JAL was added in ID and is in imm; so the target of these is
  // a register, and only the comparison stands between a branch and the fetch address.
  logic [31:0] ex_target;

  assign ex_target = (idex_q.ctrl.ct == rvp_pkg::CT_JALR) ? {ex_addr[31:1], 1'b0} : idex_q.imm;

  // A carrier has ct = CT_NONE, so it never transfers.
  logic ex_ct_taken;

  always_comb begin
    case (idex_q.ctrl.ct)
      rvp_pkg::CT_BRANCH: ex_ct_taken = idex_q.valid && ex_cond;
      rvp_pkg::CT_JAL,
      rvp_pkg::CT_JALR:   ex_ct_taken = idex_q.valid;
      default:            ex_ct_taken = 1'b0;
    endcase
  end

  // An older instruction that will flush when it commits. This is registered state; it gates
  // both the redirect and the data request (rule S1, condition 2).
  logic older_flush;

  assign older_flush = (exmem_q.valid && is_flush_class(exmem_q.cls)) ||
                       (memwb_q.valid && is_flush_class(memwb_q.cls));

  // The redirect is raised once, in the first cycle the instruction spends in EX. The flag is
  // set at the end of that cycle whether the redirect was raised or suppressed.
  logic        redir_done_q;
  logic        ex_first;
  logic        redirect;
  logic [31:2] redirect_target;

  // From IF: the PC of the instruction in ID, and whether the one that left ID at the last clock
  // edge was followed by a predicted address (docs/predictor.md section 3).
  logic [31:2] id_pc;
  logic        id_jumped;
  logic [31:2] btb_seq, btb_target;
  logic        btb_hit;

  assign ex_first = !older_flush && !redir_done_q;

  if (BTB_ENTRIES != 0) begin : g_btb
    // In the first cycle of an instruction in EX id_pc is the address at which IF went on behind
    // it. The redirect goes where the instruction really goes, unless IF went there already.
    logic        ex_check, ex_go, ex_right;
    logic [31:2] ex_seq;

    assign ex_check = idex_q.valid && !is_flush_class(idex_q.ctrl.cls) && ex_first;
    assign ex_seq   = idex_q.pc + 30'd1;
    assign ex_go    = ex_ct_taken && (idex_q.ctrl.ct != rvp_pkg::CT_JALR) && !ex_target[1];
    assign ex_right = id_jumped && (id_pc == idex_q.imm[31:2]);

    always_comb begin
      if (ex_ct_taken) begin
        redirect = ex_check && !ex_target[1] && !(ex_go && ex_right);
      end else begin
        redirect = ex_check && id_jumped;
      end
    end
    assign redirect_target = ex_ct_taken ? ex_target[31:2] : ex_seq;

    rvp_btb #(
      .ENTRIES(BTB_ENTRIES)
    ) u_btb (
      .clk_i,
      .rst_ni,
      .rd_seq_i   (btb_seq),
      .rd_hit_o   (btb_hit),
      .rd_target_o(btb_target),
      .wr_valid_i (ex_check),
      .wr_seq_i   (ex_seq),
      .wr_jumped_i(id_jumped),
      .wr_right_i (ex_right),
      .wr_taken_i (ex_go),
      .wr_target_i(idex_q.imm[31:2])
    );
  end else begin : g_no_btb
    assign redirect        = ex_ct_taken && !ex_target[1] && ex_first;
    assign redirect_target = ex_target[31:2];
    assign btb_hit         = 1'b0;
    assign btb_target      = '0;
    logic unused;
    assign unused = &{1'b0, id_jumped, btb_seq};
  end

  // --- EX: data request (sections 4.4 and 5.5, rule S1) ---------------------------------------
  logic       ex_is_mem, ex_misaligned;
  logic [1:0] ex_size;

  assign ex_is_mem = idex_q.valid && is_mem_class(idex_q.ctrl.cls);
  assign ex_size   = idex_q.ctrl.funct3[1:0];

  always_comb begin
    case (ex_size)
      rvp_pkg::SZ_BYTE: ex_misaligned = 1'b0;
      rvp_pkg::SZ_HALF: ex_misaligned = ex_addr[0];
      rvp_pkg::SZ_WORD: ex_misaligned = (ex_addr[1:0] != 2'b00);
      default:          ex_misaligned = 1'b0;     // not a legal size; the decoder rejects it
    endcase
  end

  // Exceptions detected here take effect in the same cycle: no request, no redirect, no wait.
  logic ex_exc_target, ex_exc_data;

  assign ex_exc_target = ex_ct_taken && ex_target[1];
  assign ex_exc_data   = ex_is_mem && ex_misaligned;

  // Rule S1. ex_req_ok holds conditions 1 and 2 and uses registers only. Condition 3 is the
  // one combinational path from an input to an output (section 4.6): a request may overlap
  // the response of the access ahead of it, unless that response is an error.
  logic ex_req_ok, dmem_xfer;

  assign ex_req_ok        = ex_is_mem && !ex_misaligned && !older_flush;
  assign dmem_req_valid_o = ex_req_ok && (!mem_pending || (dmem_rsp_valid_i && !dmem_rsp_err_i));
  assign dmem_xfer        = dmem_req_valid_o && dmem_req_ready_i;

  // Payload. Lanes outside the strobe, and all lanes of a load, carry 0.
  logic [3:0]  ex_strb;
  logic [31:0] ex_wdata;

  always_comb begin
    case (ex_size)
      rvp_pkg::SZ_BYTE: begin
        ex_strb  = 4'b0001 << ex_addr[1:0];
        ex_wdata = {4{ex_rs2_val[7:0]}};
      end
      rvp_pkg::SZ_HALF: begin
        ex_strb  = ex_addr[1] ? 4'b1100 : 4'b0011;
        ex_wdata = {2{ex_rs2_val[15:0]}};
      end
      default: begin
        ex_strb  = 4'b1111;
        ex_wdata = ex_rs2_val;
      end
    endcase
  end

  assign dmem_req_addr_o  = ex_addr;
  assign dmem_req_we_o    = (idex_q.ctrl.cls == rvp_pkg::CLS_STORE);
  assign dmem_req_strb_o  = ex_strb;
  assign dmem_req_wdata_o = dmem_req_we_o ? (ex_wdata & {{8{ex_strb[3]}}, {8{ex_strb[2]}},
                                                         {8{ex_strb[1]}}, {8{ex_strb[0]}}})
                                          : 32'd0;

  // --- Wait conditions and advance rules (section 5.8) ----------------------------------------
  // Stalls are rigid: a stage that cannot advance holds everything behind it, bubbles
  // included.
  assign ex_wait = (idex_q.valid && idex_q.ctrl.md && !md_done) ||
                   (ex_is_mem && !ex_misaligned && !dmem_xfer);
  assign ex_adv  = !mem_wait && !ex_wait;       // EX to MEM, an instruction or a bubble

  // The data fields load whenever MEM can take something. Only the valid bit says whether it is an
  // instruction, so the wait of EX, which is known late in the cycle, decides about one flop here.
  always_comb begin
    exmem_d = exmem_q;

    if (!mem_wait) begin
      exmem_d.pc     = idex_q.pc;
      exmem_d.cls    = idex_q.ctrl.cls;
      exmem_d.rd     = idex_q.rd;
      exmem_d.cause  = idex_q.cause;
      exmem_d.funct3 = idex_q.ctrl.funct3;
      exmem_d.csr    = idex_q.csr;
      if (idex_q.ctrl.md) begin
        exmem_d.result = md_result;
      end else begin
        exmem_d.result = alu_result;
      end

      // Misaligned target or data address: the instruction becomes a carrier. The result
      // is its mtval, the target or the data address, which the ALU has computed too.
      if (ex_exc_target) begin
        exmem_d.cls    = rvp_pkg::CLS_EXC;
        exmem_d.rd     = 5'd0;
        exmem_d.cause  = rvp_pkg::CAUSE_INSN_MISALIGNED;
        exmem_d.result = ex_target;
      end else if (ex_exc_data) begin
        exmem_d.cls = rvp_pkg::CLS_EXC;
        exmem_d.rd  = 5'd0;
        if (idex_q.ctrl.cls == rvp_pkg::CLS_LOAD) begin
          exmem_d.cause = rvp_pkg::CAUSE_LOAD_MISALIGNED;
        end else begin
          exmem_d.cause = rvp_pkg::CAUSE_STORE_MISALIGNED;
        end
      end
    end

    if (flush) begin
      exmem_d.valid = 1'b0;
    end else if (!mem_wait) begin
      exmem_d.valid = idex_q.valid && !ex_wait;
    end
  end

  // --- ID: decode, register read, holds (sections 5.4 and 5.8) --------------------------------
  logic           id_valid, id_err;
  logic [31:0]    id_insn;
  rvp_pkg::ctrl_t id_ctrl;
  rvp_pkg::csr_acc_t id_csr;
  logic [31:0]    id_imm;
  logic [4:0]     id_rd, id_rs1, id_rs2, id_cause;

  rvp_decode #(
    .RV32E(RV32E == 1),
    .EXT_M(EXT_M == 1)
  ) u_decode (
    .insn_i     (id_insn),
    .fetch_err_i(id_err),
    .ctrl_o     (id_ctrl),
    .csr_o      (id_csr),
    .imm_o      (id_imm),
    .rd_o       (id_rd),
    .rs1_o      (id_rs1),
    .rs2_o      (id_rs2),
    .cause_o    (id_cause)
  );

  // The read addresses are the raw instruction fields, which keeps the decoder out of the
  // read path. For a field the instruction does not use, 0 is kept instead of the value read.
  logic [31:0] rf_rdata1, rf_rdata2;

  rvp_regfile #(
    .RV32E   (RV32E == 1),
    .RF_RESET(RF_RESET == 1)
  ) u_regfile (
    .clk_i,
    .rst_ni,
    .we_i      (rf_we),
    .waddr_i   (memwb_q.rd),
    .wdata_i   (rf_wdata),
    .byp_data_i(memwb_q.result),
    .raddr1_i  (id_insn[19:15]),
    .rdata1_o  (rf_rdata1),
    .raddr2_i  (id_insn[24:20]),
    .rdata2_o  (rf_rdata2)
  );

  // Load-use hold: the instruction in ID, as decoded, reads the destination of a load in EX.
  // id_rs1 and id_rs2 are 0 for an operand that is not read, and so never match.
  logic load_use_hold;

  assign load_use_hold = idex_q.valid && (idex_q.ctrl.cls == rvp_pkg::CLS_LOAD) &&
                         (idex_q.rd != 5'd0) &&
                         ((idex_q.rd == id_rs1) || (idex_q.rd == id_rs2));

  // CSR hold: a CSR instruction that is not a carrier is in EX, MEM or WB.
  logic csr_hold;

  assign csr_hold = (idex_q.valid  && (idex_q.ctrl.cls == rvp_pkg::CLS_CSR)) ||
                    (exmem_q.valid && (exmem_q.cls     == rvp_pkg::CLS_CSR)) ||
                    (memwb_q.valid && (memwb_q.cls     == rvp_pkg::CLS_CSR));

  // Forwarding selects for the instruction's first cycle in EX (section 5.9). An operand that is
  // not read, or is x0, has index 0 and so selects its own register, which then holds 0. This does
  // not hold for an interrupt carrier: its operands are those of the instruction it replaces.
  logic fwd1_mem, fwd1_wb, fwd2_mem, fwd2_wb;

  assign fwd1_mem = idex_q.valid  && (idex_q.rd  != 5'd0) && (idex_q.rd  == id_rs1);
  assign fwd2_mem = idex_q.valid  && (idex_q.rd  != 5'd0) && (idex_q.rd  == id_rs2);
  assign fwd1_wb  = exmem_q.valid && (exmem_q.rd != 5'd0) && (exmem_q.rd == id_rs1);
  assign fwd2_wb  = exmem_q.valid && (exmem_q.rd != 5'd0) && (exmem_q.rd == id_rs2);

  // Target of a branch or JAL. It takes the place of the immediate, which these do not use again.
  // The adder has the immediate straight from the instruction word: id_imm comes from behind the
  // check for illegal instructions, and the sum would wait for it. Bit 3 of the opcode tells JAL
  // from a branch; for any other instruction the sum is not used.
  logic        id_pc_rel;
  logic [31:0] id_offset, id_target;

  assign id_pc_rel = (id_ctrl.ct == rvp_pkg::CT_BRANCH) || (id_ctrl.ct == rvp_pkg::CT_JAL);
  assign id_offset = {{12{id_insn[31]}},
                      id_insn[3] ? {id_insn[19:12], id_insn[20]} : {{8{id_insn[31]}}, id_insn[7]},
                      id_insn[30:25], id_insn[3] ? id_insn[24:21] : id_insn[11:8], 1'b0};
  assign id_target = {id_pc, 2'b00} + id_offset;

  logic id_wait, id_adv;

  assign id_wait = load_use_hold || csr_hold;
  assign id_adv  = id_valid && !mem_wait && !ex_wait && !id_wait && !redirect && !flush;

  // As in EX/MEM, the data fields load whenever EX can take something, and the holds, the redirect
  // and the flush decide about the valid bit only.
  always_comb begin
    idex_d = idex_q;

    if (ex_adv) begin
      idex_d.pc    = id_pc;
      idex_d.ctrl  = id_ctrl;
      idex_d.rd    = id_rd;
      idex_d.rs1   = id_rs1;
      idex_d.rs2   = id_rs2;
      idex_d.op1   = (id_rs1 == 5'd0) ? 32'd0 : rf_rdata1;
      idex_d.op2   = (id_rs2 == 5'd0) ? 32'd0 : rf_rdata2;
      idex_d.imm   = id_pc_rel ? id_target : id_imm;
      idex_d.cause = id_cause;
      idex_d.csr   = id_csr;

      // While an interrupt is requested, whatever leaves ID does so as an interrupt carrier:
      // it keeps its PC and loses every action (section 5.12). The immediate is left as it
      // is; mtval of an interrupt is 0 by class, not taken from the result.
      if (irq_req) begin
        idex_d.ctrl.cls     = rvp_pkg::CLS_IRQ;
        idex_d.ctrl.opa_sel = rvp_pkg::OPA_RS1;
        idex_d.ctrl.opb_sel = rvp_pkg::OPB_IMM;
        idex_d.ctrl.ct      = rvp_pkg::CT_NONE;
        idex_d.ctrl.md      = 1'b0;
        idex_d.rd           = 5'd0;
        idex_d.rs1          = 5'd0;
        idex_d.rs2          = 5'd0;
        idex_d.cause        = irq_cause;
      end
    end else begin
      // Operand capture (H6): the instruction stays in EX while the producers of its
      // operands move on, so the forwarded values are kept in its own registers.
      idex_d.op1 = ex_rs1_val;
      idex_d.op2 = ex_rs2_val;
    end

    if (flush) begin
      idex_d.valid = 1'b0;
    end else if (ex_adv) begin
      idex_d.valid = id_adv;
    end
  end

  // --- IF (section 5.3) -----------------------------------------------------------------------
  rvp_fetch #(
    .FETCH_DEPTH(FETCH_DEPTH),
    .PREDICT    ((BTB_ENTRIES != 0) ? 1 : 0),
    .RESET_PC   (RESET_PC)
  ) u_fetch (
    .clk_i,
    .rst_ni,
    .imem_req_valid_o,
    .imem_req_ready_i,
    .imem_req_addr_o,
    .imem_rsp_valid_i,
    .imem_rsp_rdata_i,
    .imem_rsp_err_i,
    .ex_redirect_i(redirect),
    .ex_target_i  (redirect_target),
    .wb_flush_i   (flush),
    .wb_target_i  (flush_target),
    .btb_seq_o    (btb_seq),
    .btb_hit_i    (btb_hit),
    .btb_target_i (btb_target),
    .id_valid_o   (id_valid),
    .id_pc_o      (id_pc),
    .id_insn_o    (id_insn),
    .id_err_o     (id_err),
    .id_pop_i     (id_adv),
    .jumped_o     (id_jumped)
  );

  // --- Registers ------------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      idex_q       <= '0;
      exmem_q      <= '0;
      memwb_q      <= '0;
      redir_done_q <= 1'b0;
      fwd1_mem_q   <= 1'b0;
      fwd1_wb_q    <= 1'b0;
      fwd2_mem_q   <= 1'b0;
      fwd2_wb_q    <= 1'b0;
    end else begin
      idex_q       <= idex_d;
      exmem_q      <= exmem_d;
      memwb_q      <= memwb_d;
      // 1 from the second cycle an instruction spends in EX.
      redir_done_q <= idex_q.valid && !ex_adv && !flush;
      // Means something only in the first cycle an instruction spends in EX, and is 0 from its second
      // cycle on. With a bubble in EX it can be 1.
      fwd1_mem_q   <= ex_adv && fwd1_mem;
      fwd1_wb_q    <= ex_adv && fwd1_wb;
      fwd2_mem_q   <= ex_adv && fwd2_mem;
      fwd2_wb_q    <= ex_adv && fwd2_wb;
    end
  end

`ifdef RVP_RVFI
  // --- Trace port (section 4.7) ---------------------------------------------------------------
  // The observer only watches; nothing comes back from it.
  rvp_rvfi u_rvfi (
    .clk_i,
    .rst_ni,
    .id_adv_i        (id_adv),
    .id_insn_i       (id_insn),
    .ex_adv_i        (ex_adv),
    .ex_pc_i         (idex_q.pc),
    .ex_rs1_i        (idex_q.rs1),
    .ex_rs2_i        (idex_q.rs2),
    .ex_rs1_val_i    (ex_rs1_val),
    .ex_rs2_val_i    (ex_rs2_val),
    .ex_taken_i      (ex_ct_taken),
    .ex_target_i     (ex_target[31:2]),
    .ex_req_i        (dmem_xfer),
    .dmem_req_addr_i (dmem_req_addr_o),
    .dmem_req_we_i   (dmem_req_we_o),
    .dmem_req_strb_i (dmem_req_strb_o),
    .dmem_req_wdata_i(dmem_req_wdata_o),
    .mem_adv_i       (!mem_wait),
    .dmem_rsp_rdata_i,
    .wb_valid_i      (memwb_q.valid),
    .wb_cls_i        (memwb_q.cls),
    .wb_cause_i      (memwb_q.cause),
    .wb_pc_i         (memwb_q.pc),
    .wb_rf_we_i      (rf_we),
    .wb_rf_waddr_i   (memwb_q.rd),
    .wb_rf_wdata_i   (rf_wdata),
    .wb_flush_i      (flush),
    .wb_target_i     (flush_target),
    .csr_old_i       (csr_trace_old),
    .csr_new_i       (csr_trace_new),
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
  );
`endif

`ifdef RVP_ASSERT
  // Shadow state for the checks; none of it feeds the design.
  logic        a_dropped;
  assign a_dropped = older_flush || (idex_q.ctrl.cls == rvp_pkg::CLS_IRQ);
  logic        a_redirected_q;                 // the instruction in EX has raised its redirect
  logic        a_ex_first_q;                   // the instruction in EX is there for the first cycle
  logic        a_dreq_wait_q;                  // a request was left waiting in the last cycle
  logic [31:0] a_dreq_addr_q, a_dreq_wdata_q;
  logic [3:0]  a_dreq_strb_q;
  logic        a_dreq_we_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      a_dreq_wait_q  <= 1'b0;
      a_dreq_addr_q  <= '0;
      a_dreq_wdata_q <= '0;
      a_dreq_strb_q  <= '0;
      a_dreq_we_q    <= 1'b0;
      a_redirected_q <= 1'b0;
      a_ex_first_q   <= 1'b0;
    end else begin
      a_redirected_q <= (redirect || a_redirected_q) && !ex_adv && !flush;
      a_ex_first_q   <= id_adv;
      a_dreq_wait_q  <= dmem_req_valid_o && !dmem_req_ready_i;
      a_dreq_addr_q  <= dmem_req_addr_o;
      a_dreq_wdata_q <= dmem_req_wdata_o;
      a_dreq_strb_q  <= dmem_req_strb_o;
      a_dreq_we_q    <= dmem_req_we_o;
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // Section 5.8: a redirect from EX and a commit flush never coincide.
      a_redirect_not_flush: assert (!(redirect && flush));
      // Rule P2 on the data interface: a waiting request stays, unchanged.
      a_dreq_stable:        assert (!a_dreq_wait_q ||
                                    (dmem_req_valid_o &&
                                     (dmem_req_addr_o  == a_dreq_addr_q)  &&
                                     (dmem_req_we_o    == a_dreq_we_q)    &&
                                     (dmem_req_strb_o  == a_dreq_strb_q)  &&
                                     (dmem_req_wdata_o == a_dreq_wdata_q)));
      // Rule S1, condition 2, and its consequence for the commit flush.
      a_s1_older_flush:     assert (!(dmem_req_valid_o && older_flush));
      a_flush_mem_idle:     assert (!(flush && mem_pending));
      // Section 5.9: EX never needs the result of a load that is still in MEM.
      a_no_load_fwd:        assert (!(idex_q.valid && exmem_q.valid &&
                                      (exmem_q.cls == rvp_pkg::CLS_LOAD) &&
                                      (exmem_q.rd != 5'd0) &&
                                      ((exmem_q.rd == idex_q.rs1) ||
                                       (exmem_q.rd == idex_q.rs2))));
      // The offset that ID adds to the PC is the decoder's immediate wherever the sum is used.
      a_id_offset:          assert (!(id_valid && id_pc_rel) || (id_offset == id_imm));
      // The selects made in ID are what a compare in EX would give in the instruction's first
      // cycle there, and 0 afterwards. An interrupt carrier has no operands, and an instruction
      // behind one that will flush is dropped.
      a_fwd1_mem:           assert (!idex_q.valid || a_dropped ||
                                    (fwd1_mem_q == (a_ex_first_q && exmem_q.valid &&
                                                    (exmem_q.rd != 5'd0) &&
                                                    (exmem_q.rd == idex_q.rs1))));
      a_fwd2_mem:           assert (!idex_q.valid || a_dropped ||
                                    (fwd2_mem_q == (a_ex_first_q && exmem_q.valid &&
                                                    (exmem_q.rd != 5'd0) &&
                                                    (exmem_q.rd == idex_q.rs2))));
      a_fwd1_wb:            assert (!idex_q.valid || a_dropped ||
                                    (fwd1_wb_q == (a_ex_first_q && memwb_q.valid &&
                                                   (memwb_q.rd != 5'd0) &&
                                                   (memwb_q.rd == idex_q.rs1))));
      a_fwd2_wb:            assert (!idex_q.valid || a_dropped ||
                                    (fwd2_wb_q == (a_ex_first_q && memwb_q.valid &&
                                                   (memwb_q.rd != 5'd0) &&
                                                   (memwb_q.rd == idex_q.rs2))));
      // CSR hold: EX holds a bubble while MEM or WB holds a CSR instruction, and nothing
      // leaves ID while WB holds one (the write-through value would be wrong, section 5.4).
      a_csr_ex_bubble:      assert (!(idex_q.valid &&
                                      ((exmem_q.valid && (exmem_q.cls == rvp_pkg::CLS_CSR)) ||
                                       (memwb_q.valid && (memwb_q.cls == rvp_pkg::CLS_CSR)))));
      a_csr_id_hold:        assert (!(id_adv && memwb_q.valid &&
                                      (memwb_q.cls == rvp_pkg::CLS_CSR)));
      // x0 is never written, and a carrier writes nothing.
      a_no_x0_write:        assert (!(rf_we && (memwb_q.rd == 5'd0)));
      a_carrier_no_rd:      assert (!(memwb_q.valid && (memwb_q.rd != 5'd0) &&
                                      is_flush_class(memwb_q.cls)));
      // An instruction raises its redirect once, however long it stays in EX.
      a_redirect_once:      assert (!(redirect && a_redirected_q));
      a_ex_exc_no_wait:     assert (!((ex_exc_target || ex_exc_data) && ex_wait));
    end
  end
`endif

endmodule
