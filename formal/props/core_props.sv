// Project-owned properties of rvp_core for proof by induction (docs/spec.md section 8.4,
// docs/formal.md). Read by the Yosys front end only.
//
// The design is the unmodified RTL. Its registers are seen here through wires that carry the
// hierarchical name as an escaped identifier and the attribute hierconn: "flatten" connects
// such a wire to the register of that name. A name that does not exist would leave the wire
// without a driver, which the run script treats as an error.
//
// Each group below has the property itself (names starting with p_) and, where the property
// alone is not inductive, the statements about the registers in between that make it so (names
// starting with i_). Both are asserted: nothing here is assumed except the slave rules P4 and
// P5, a reset in the first cycle only, what a group says about its symbolic memory word, and the
// timing assumptions of PROPS_LAT, PROPS_LIVE and PROPS_ZERO_WAIT.
//
// Groups, chosen by macro: PROPS_RTL (the assertions in the RTL and the protocol checker),
// PROPS_REG, PROPS_PC, PROPS_INSN, PROPS_BUS, PROPS_TRAP, PROPS_CSR, PROPS_LAT, PROPS_SEM, and with a target
// buffer PROPS_GUESS.

`ifndef RVP_FORMAL_DEPTH
`define RVP_FORMAL_DEPTH 3
`endif
// Entries of the branch target buffer; not 0 also needs btb_oracle.sv in place of rvp_btb.sv
`ifndef RVP_FORMAL_BTB
`define RVP_FORMAL_BTB 0
`endif

module core_props (
  input logic clk_i
);
  localparam int unsigned FETCH_DEPTH = `RVP_FORMAL_DEPTH;
`ifdef RVP_FORMAL_TINY
  localparam bit          RV32E    = 1'b1;
  localparam bit          EXT_M    = 1'b0;
  localparam bit          RF_RESET = 1'b1;
  localparam logic [31:0] RESET_PC = 32'h0000_0000;
`else
  localparam bit          RV32E    = 1'b0;
  localparam bit          EXT_M    = 1'b1;
  localparam bit          RF_RESET = 1'b0;
  localparam logic [31:0] RESET_PC = 32'h8000_0000;
`endif

  // --- Free inputs, reset in the first cycle --------------------------------------------------
  (* anyseq *) logic        imem_req_ready, imem_rsp_valid, imem_rsp_err;
  (* anyseq *) logic [31:0] imem_rsp_rdata;
  (* anyseq *) logic        dmem_req_ready, dmem_rsp_valid, dmem_rsp_err;
  (* anyseq *) logic [31:0] dmem_rsp_rdata;
  (* anyseq *) logic        irq_ext, irq_soft, irq_timer;

  logic rst_ni;
  assign rst_ni = !$initstate;

  logic        imem_req_valid, dmem_req_valid, dmem_req_we;
  logic [31:0] imem_req_addr, dmem_req_addr, dmem_req_wdata;
  logic [3:0]  dmem_req_strb;

  logic        rvfi_valid, rvfi_trap, rvfi_halt, rvfi_intr, rvfi_mem_fault;
  logic [63:0] rvfi_order;
  logic [31:0] rvfi_insn, rvfi_rs1_rdata, rvfi_rs2_rdata, rvfi_rd_wdata, rvfi_pc_rdata, rvfi_pc_wdata;
  logic [31:0] rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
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

  rvp_core #(
    .RV32E      (RV32E),
    .EXT_M      (EXT_M),
    .RF_RESET   (RF_RESET),
    .RESET_PC   (RESET_PC),
    .BTB_ENTRIES(`RVP_FORMAL_BTB),
    .FETCH_DEPTH(FETCH_DEPTH)
  ) dut (
    .clk_i, .rst_ni,
    .imem_req_valid_o(imem_req_valid), .imem_req_ready_i(imem_req_ready), .imem_req_addr_o(imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid), .imem_rsp_rdata_i(imem_rsp_rdata), .imem_rsp_err_i(imem_rsp_err),
    .dmem_req_valid_o(dmem_req_valid), .dmem_req_ready_i(dmem_req_ready), .dmem_req_addr_o(dmem_req_addr),
    .dmem_req_we_o(dmem_req_we), .dmem_req_strb_o(dmem_req_strb), .dmem_req_wdata_o(dmem_req_wdata),
    .dmem_rsp_valid_i(dmem_rsp_valid), .dmem_rsp_rdata_i(dmem_rsp_rdata), .dmem_rsp_err_i(dmem_rsp_err),
    .irq_ext_i(irq_ext), .irq_soft_i(irq_soft), .irq_timer_i(irq_timer),
    .rvfi_valid, .rvfi_order, .rvfi_insn, .rvfi_trap, .rvfi_halt, .rvfi_intr, .rvfi_mode, .rvfi_ixl,
    .rvfi_rs1_addr, .rvfi_rs2_addr, .rvfi_rs1_rdata, .rvfi_rs2_rdata, .rvfi_rd_addr, .rvfi_rd_wdata,
    .rvfi_pc_rdata, .rvfi_pc_wdata, .rvfi_mem_addr, .rvfi_mem_rmask, .rvfi_mem_wmask, .rvfi_mem_rdata,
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
    .rvfi_ext_irq_valid, .rvfi_ext_irq_cause, .rvfi_ext_irq_mip, .rvfi_ext_mip
  );

  // --- Slave rules (assumed) and master rules (asserted) --------------------------------------
  logic [7:0] i_out, d_out;

  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32), .SLAVE_ASSUME(1'b1)) u_ichk (
    .clk_i, .rst_ni, .req_valid_i(imem_req_valid), .req_ready_i(imem_req_ready),
    .req_payload_i(imem_req_addr), .rsp_valid_i(imem_rsp_valid), .outstanding_o(i_out));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69), .SLAVE_ASSUME(1'b1)) u_dchk (
    .clk_i, .rst_ni, .req_valid_i(dmem_req_valid), .req_ready_i(dmem_req_ready),
    .req_payload_i({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}),
    .rsp_valid_i(dmem_rsp_valid), .outstanding_o(d_out));

  // --- Views of the design's registers --------------------------------------------------------
  // The layouts repeat the struct declarations in rvp_core and rvp_rvfi. If they drift apart
  // the fields move and the statements below fail.
  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::ctrl_t  ctrl;
    logic [4:0]      rd;
    logic [4:0]      rs1;
    logic [4:0]      rs2;
    logic [31:0]     op1;
    logic [31:0]     op2;
    logic [31:0]     imm;
    logic [4:0]      cause;
    rvp_pkg::csr_acc_t csr;
  } idex_t;
  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;
    logic [4:0]      cause;
    logic [2:0]      funct3;
    rvp_pkg::csr_acc_t csr;
  } exmem_t;
  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;
    logic [4:0]      cause;
    rvp_pkg::csr_acc_t csr;
  } memwb_t;
  typedef struct packed {
    logic [31:0] insn;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [31:0] rs1_val;
    logic [31:0] rs2_val;
    logic [31:2] next_pc;
    logic [31:2] addr;
    logic [3:0]  rmask;
    logic [3:0]  wmask;
    logic [31:0] wdata;
  } shadow_t;

  idex_t   e;                      // the instruction in EX
  exmem_t  m;                      // in MEM
  memwb_t  w;                      // in WB
  shadow_t mr, wr;                 // the observer's registers for MEM and WB

  localparam int unsigned CW   = $clog2(FETCH_DEPTH + 1);
  localparam int unsigned NREG = RV32E ? 16 : 32;

  (* hierconn *) wire [$bits(e)-1:0]   \dut.idex_q ;
  (* hierconn *) wire [$bits(m)-1:0]  \dut.exmem_q ;
  (* hierconn *) wire [$bits(w)-1:0]  \dut.memwb_q ;
  (* hierconn *) wire [$bits(mr)-1:0] \dut.u_rvfi.mem_q ;
  (* hierconn *) wire [$bits(mr)-1:0] \dut.u_rvfi.wb_q ;
  (* hierconn *) wire [31:0]                \dut.u_rvfi.ex_insn_q ;
  (* hierconn *) wire                       \dut.redir_done_q ;
  (* hierconn *) wire                       \dut.redirect ;
  (* hierconn *) wire                       \dut.ex_ct_taken ;
  (* hierconn *) wire [31:0]                \dut.ex_target ;
  (* hierconn *) wire [31:0]                \dut.ex_rs1_val ;
  (* hierconn *) wire [31:0]                \dut.ex_rs2_val ;
  (* hierconn *) wire                       \dut.id_adv ;
  (* hierconn *) wire [4:0]                 \dut.id_rs1 ;
  (* hierconn *) wire [4:0]                 \dut.id_rs2 ;
  (* hierconn *) wire [31:0]                \dut.rf_rdata1 ;
  (* hierconn *) wire [31:0]                \dut.rf_rdata2 ;
  (* hierconn *) wire [CW-1:0]              \dut.u_fetch.count_q ;
  (* hierconn *) wire [CW-1:0]              \dut.u_fetch.out_q ;
  (* hierconn *) wire [CW-1:0]              \dut.u_fetch.disc_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.head_pc_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.fetch_pc_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.hold_addr_q ;
  (* hierconn *) wire                       \dut.u_fetch.held_q ;
  (* hierconn *) wire                       \dut.u_fetch.stale_q ;
  (* hierconn *) wire                       \dut.u_fetch.fetch_en_q ;
  (* hierconn *) wire [32*FETCH_DEPTH-1:0]  \dut.u_fetch.word_q ;
  (* hierconn *) wire [FETCH_DEPTH-1:0]     \dut.u_fetch.err_q ;
  (* hierconn *) wire                       \dut.u_fetch.follow_q ;
  (* hierconn *) wire                       \dut.u_fetch.jump_q ;
  (* hierconn *) wire                       \dut.u_fetch.jump_head_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.jump_pc_q ;
  (* hierconn *) wire [30*FETCH_DEPTH-1:0]  \dut.u_fetch.a_out_addr_q ;
  (* hierconn *) wire                       \dut.u_fetch.a_prev_wait_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.a_prev_addr_q ;
  (* hierconn *) wire                       \dut.u_fetch.a_after_redirect_q ;
  (* hierconn *) wire [31:2]                \dut.u_fetch.a_target_q ;

  logic [31:0]   er_insn;          // and its instruction word for EX
  logic [CW-1:0] f_count, f_out, f_disc;
  logic [31:2]   f_head_pc;

  assign e         = \dut.idex_q ;
  assign m         = \dut.exmem_q ;
  assign w         = \dut.memwb_q ;
  assign mr        = \dut.u_rvfi.mem_q ;
  assign wr        = \dut.u_rvfi.wb_q ;
  assign er_insn   = \dut.u_rvfi.ex_insn_q ;
  assign f_count   = \dut.u_fetch.count_q ;
  assign f_out     = \dut.u_fetch.out_q ;
  assign f_disc    = \dut.u_fetch.disc_q ;
  assign f_head_pc = \dut.u_fetch.head_pc_q ;

  logic [CW-1:0] f_jump_pos;       // place of the jumper in the FIFO, the head is 1
  assign f_jump_pos = \dut.u_fetch.jump_head_q ? CW'(1) : CW'(2);

  // The PC of the instruction that has i kept ones before it in the FIFO and on the way to it. Behind
  // the jumper (docs/predictor.md section 3) they go on at the predicted address.
  function automatic logic [31:2] pc_at(input logic [CW-1:0] i, input logic [31:2] head, input logic jump,
                                        input logic [CW-1:0] pos, input logic [31:2] to);
    pc_at = (jump && (i >= pos)) ? (to + 30'(i - pos)) : (head + 30'(i));
  endfunction
  // The address that is requested next, or is waiting for ready
  logic [31:2] f_next;
  assign f_next = (\dut.u_fetch.held_q && !\dut.u_fetch.stale_q ) ? \dut.u_fetch.hold_addr_q : \dut.u_fetch.fetch_pc_q ;

  // Flush-class instructions: nothing younger will commit.
  logic e_fl, m_fl, w_fl, m_mem, w_wr, e_irq, m_irq, w_irq;
  assign e_fl  = e.valid && e.ctrl.cls[2];
  assign m_fl  = m.valid && m.cls[2];
  assign w_fl  = w.valid && w.cls[2];
  assign m_mem = m.valid && ((m.cls == rvp_pkg::CLS_LOAD) || (m.cls == rvp_pkg::CLS_STORE));
  assign w_wr  = w.valid && (w.rd != 5'd0);
  assign e_irq = e.valid && (e.ctrl.cls == rvp_pkg::CLS_IRQ);
  assign m_irq = m.valid && (m.cls == rvp_pkg::CLS_IRQ);
  assign w_irq = w.valid && (w.cls == rvp_pkg::CLS_IRQ);

  // --- Statements every group builds on -------------------------------------------------------
  always @(posedge clk_i) begin
    if (rst_ni) begin
      // The checkers count what the design counts.
      i_ichk_out:    assert (i_out == 8'(f_out));
      i_dchk_out:    assert (d_out == (m_mem ? 8'd1 : 8'd0));
      // A carrier writes no register and is not a control transfer.
      i_e_carrier:   assert (!e_fl || ((e.rd == 5'd0) && (e.ctrl.ct == rvp_pkg::CT_NONE) && !e.ctrl.md));
      i_m_carrier:   assert (!m_fl || (m.rd == 5'd0));
      i_w_carrier:   assert (!w_fl || (w.rd == 5'd0));
      // Nothing follows a CSR instruction into the pipeline before it has committed.
      i_csr_alone:   assert (!(m.valid && (m.cls == rvp_pkg::CLS_CSR)) || !e.valid);
      i_csr_alone_w: assert (!(w.valid && (w.cls == rvp_pkg::CLS_CSR)) || (!e.valid && !m.valid));
      i_e_csr_ct:    assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_CSR)) || (e.ctrl.ct == rvp_pkg::CT_NONE));
      // A multiply or divide is an ordinary instruction, and exists only with the unit.
      i_md_class:    assert (!(e.valid && e.ctrl.md) || (EXT_M && (e.ctrl.cls == rvp_pkg::CLS_ORDINARY) &&
                             (e.ctrl.ct == rvp_pkg::CT_NONE)));
      i_e_store_rd:  assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_STORE)) ||
                             ((e.rd == 5'd0) && (e.ctrl.ct == rvp_pkg::CT_NONE)));
      i_e_load_ct:   assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_LOAD)) || (e.ctrl.ct == rvp_pkg::CT_NONE));
      i_m_store_rd:  assert (!(m.valid && (m.cls == rvp_pkg::CLS_STORE)) || (m.rd == 5'd0));
      i_rd_range:    assert (!RV32E || (!(e.valid && e.rd[4]) && !(m.valid && m.rd[4]) && !(w.valid && w.rd[4]) &&
                                        !(e.valid && (e.rs1[4] || e.rs2[4]))));
      i_redir_done:  assert (!\dut.redir_done_q || e.valid);
      // Fetch counters, hold register and the design's own shadow registers.
      i_f_room:      assert (8'(f_count) + 8'(f_out) <= 8'(FETCH_DEPTH));
      i_f_disc:      assert (f_disc <= f_out);
      i_f_en:        assert (\dut.u_fetch.fetch_en_q ||
                             (!\dut.u_fetch.held_q && (f_count == '0) && (f_out == '0)));
      i_f_stale:     assert (!\dut.u_fetch.stale_q || \dut.u_fetch.held_q );
      // While a stale request waits, everything outstanding is discarded and nothing is buffered.
      i_f_stale_all: assert (!\dut.u_fetch.stale_q || ((f_disc == f_out) && (f_count == '0)));
      i_f_wait:      assert (\dut.u_fetch.a_prev_wait_q == \dut.u_fetch.held_q );
      i_f_wait_addr: assert (!\dut.u_fetch.held_q || (\dut.u_fetch.a_prev_addr_q == \dut.u_fetch.hold_addr_q ));
      i_f_target:    assert (!\dut.u_fetch.a_after_redirect_q || (f_head_pc == \dut.u_fetch.a_target_q ));
      i_f_held_addr: assert (!\dut.u_fetch.held_q || \dut.u_fetch.stale_q || (`RVP_FORMAL_BTB != 0) ||
                             (\dut.u_fetch.hold_addr_q == \dut.u_fetch.fetch_pc_q ));
      i_f_next:      assert (f_next == pc_at(f_count + f_out - f_disc, f_head_pc, \dut.u_fetch.jump_q ,
                                             f_jump_pos, \dut.u_fetch.jump_pc_q ));
      i_f_jump:      assert (!\dut.u_fetch.jump_q || (f_jump_pos <= f_count + f_out - f_disc));
      // A jumper with no kept instruction behind it: the request for the predicted address waits.
      i_f_jump_last: assert (!\dut.u_fetch.jump_q || (f_jump_pos!= f_count + f_out - f_disc) ||
                             (\dut.u_fetch.held_q && !\dut.u_fetch.stale_q ));
      // A redirect forgets the instruction whose successor was still to be chosen.
      i_f_follow:    assert (!(\dut.u_fetch.follow_q && \dut.u_fetch.stale_q ));
      // Answers come in order, so nothing is left to discard once an instruction is in the FIFO.
      i_f_disc_none: assert ((f_count == '0) || (f_disc == '0));
      // A held request, kept or stale, was granted a place in the FIFO.
      i_f_held_room: assert (!\dut.u_fetch.held_q || (8'(f_count) + 8'(f_out) < 8'(FETCH_DEPTH)));
    end
  end
  // A fetch that failed enters the FIFO as the word 0, which is not an instruction.
  for (genvar i = 0; i < FETCH_DEPTH; i++) begin : g_err_word
    always @(posedge clk_i) begin
      if (rst_ni) i_err_word: assert (!\dut.u_fetch.err_q [i] || (\dut.u_fetch.word_q [32*i +: 32] == 32'd0));
    end
  end
  // The forwarding selects are made while the instruction is in ID (spec section 5.9). Of an
  // instruction that is not going to be dropped they say which stage has the operand, MEM before WB.
  // An operand that is not read has index 0, no select and the value 0. An interrupt carrier has
  // index 0 too, but its operand registers hold anything.
  (* hierconn *) wire \dut.fwd1_mem_q ;
  (* hierconn *) wire \dut.fwd1_wb_q ;
  (* hierconn *) wire \dut.fwd2_mem_q ;
  (* hierconn *) wire \dut.fwd2_wb_q ;
  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_fwd1_zero: assert (!(e.valid && !e_irq && (e.rs1 == 5'd0)) ||
                           (!\dut.fwd1_mem_q && !\dut.fwd1_wb_q && (e.op1 == 32'd0)));
      i_fwd2_zero: assert (!(e.valid && !e_irq && (e.rs2 == 5'd0)) ||
                           (!\dut.fwd2_mem_q && !\dut.fwd2_wb_q && (e.op2 == 32'd0)));
      i_fwd1_prio: assert (!(e.valid && !e_irq && !m_fl && !w_fl && \dut.fwd1_wb_q && !\dut.fwd1_mem_q ) ||
                           !(m.valid && (m.rd == e.rs1)));
      i_fwd2_prio: assert (!(e.valid && !e_irq && !m_fl && !w_fl && \dut.fwd2_wb_q && !\dut.fwd2_mem_q ) ||
                           !(m.valid && (m.rd == e.rs2)));
    end
  end
  // The outstanding requests that are not discarded are for the addresses in this order.
  for (genvar i = 0; i < FETCH_DEPTH; i++) begin : g_out
    always @(posedge clk_i) begin
      if (rst_ni) i_f_out_addr: assert (!((CW'(i) >= f_disc) && (CW'(i) < f_out)) ||
        (\dut.u_fetch.a_out_addr_q [30*i +: 30] == pc_at(f_count + CW'(i) - f_disc, f_head_pc, \dut.u_fetch.jump_q ,
                                                         f_jump_pos, \dut.u_fetch.jump_pc_q )));
    end
  end

`ifdef PROPS_REG
  // --- Register consistency -------------------------------------------------------------------
  // p_rs1, p_rs2: every record shows, for any register it reads, the value that the last
  // record with that destination wrote (with RF_RESET = 1 also the reset value 0). This is the
  // "reg" check of riscv-formal without its bound.
  (* anyconst *) logic [4:0] r;
  logic [31:0] r_val;              // register r after the last record
  logic        r_known;            // it has been written, or is reset

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      r_val   <= 32'd0;
      r_known <= RF_RESET;
    end else if (rvfi_valid && (r != 5'd0) && (rvfi_rd_addr == r)) begin
      r_val   <= rvfi_rd_wdata;
      r_known <= 1'b1;
    end
  end

  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[1] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[2] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[3] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[4] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[5] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[6] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[7] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[8] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[9] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[10] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[11] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[12] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[13] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[14] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[15] ;
`ifndef RVP_FORMAL_TINY
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[16] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[17] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[18] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[19] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[20] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[21] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[22] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[23] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[24] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[25] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[26] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[27] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[28] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[29] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[30] ;
  (* hierconn *) wire [31:0] \dut.u_regfile.reg_q[31] ;
`endif
  wire [31:0] rf_view [1:NREG-1];
  assign rf_view[1] = \dut.u_regfile.reg_q[1] ;
  assign rf_view[2] = \dut.u_regfile.reg_q[2] ;
  assign rf_view[3] = \dut.u_regfile.reg_q[3] ;
  assign rf_view[4] = \dut.u_regfile.reg_q[4] ;
  assign rf_view[5] = \dut.u_regfile.reg_q[5] ;
  assign rf_view[6] = \dut.u_regfile.reg_q[6] ;
  assign rf_view[7] = \dut.u_regfile.reg_q[7] ;
  assign rf_view[8] = \dut.u_regfile.reg_q[8] ;
  assign rf_view[9] = \dut.u_regfile.reg_q[9] ;
  assign rf_view[10] = \dut.u_regfile.reg_q[10] ;
  assign rf_view[11] = \dut.u_regfile.reg_q[11] ;
  assign rf_view[12] = \dut.u_regfile.reg_q[12] ;
  assign rf_view[13] = \dut.u_regfile.reg_q[13] ;
  assign rf_view[14] = \dut.u_regfile.reg_q[14] ;
  assign rf_view[15] = \dut.u_regfile.reg_q[15] ;
`ifndef RVP_FORMAL_TINY
  assign rf_view[16] = \dut.u_regfile.reg_q[16] ;
  assign rf_view[17] = \dut.u_regfile.reg_q[17] ;
  assign rf_view[18] = \dut.u_regfile.reg_q[18] ;
  assign rf_view[19] = \dut.u_regfile.reg_q[19] ;
  assign rf_view[20] = \dut.u_regfile.reg_q[20] ;
  assign rf_view[21] = \dut.u_regfile.reg_q[21] ;
  assign rf_view[22] = \dut.u_regfile.reg_q[22] ;
  assign rf_view[23] = \dut.u_regfile.reg_q[23] ;
  assign rf_view[24] = \dut.u_regfile.reg_q[24] ;
  assign rf_view[25] = \dut.u_regfile.reg_q[25] ;
  assign rf_view[26] = \dut.u_regfile.reg_q[26] ;
  assign rf_view[27] = \dut.u_regfile.reg_q[27] ;
  assign rf_view[28] = \dut.u_regfile.reg_q[28] ;
  assign rf_view[29] = \dut.u_regfile.reg_q[29] ;
  assign rf_view[30] = \dut.u_regfile.reg_q[30] ;
  assign rf_view[31] = \dut.u_regfile.reg_q[31] ;
`endif

  // The value of register r at the turn of the instruction in MEM and of the one in EX: the
  // youngest older writer's result, else what is committed. w_wr and m_wr never see a load
  // whose data is not there yet, which i_no_load_use states.
  logic        w_r, m_r, m_known, e_known;
  logic [31:0] m_turn, e_turn;
  assign w_r     = w_wr && (w.rd == r);
  assign m_r     = m.valid && (m.rd == r) && (r != 5'd0);
  assign m_known = r_known || w_r;
  assign m_turn  = w_r ? w.result : r_val;
  assign e_known = m_known || m_r;
  assign e_turn  = m_r ? m.result : m_turn;

  for (genvar i = 1; i < NREG; i++) begin : g_rf
    always @(posedge clk_i) begin
      if (rst_ni) i_rf: assert ((r != 5'(i)) || !r_known || (rf_view[i] == r_val));
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni && (r != 5'd0) && (32'(r) < NREG)) begin
      p_rs1:         assert (!(rvfi_valid && r_known && (rvfi_rs1_addr == r)) || (rvfi_rs1_rdata == r_val));
      p_rs2:         assert (!(rvfi_valid && r_known && (rvfi_rs2_addr == r)) || (rvfi_rs2_rdata == r_val));
      i_m_rs1:       assert (!(m.valid && !w_fl && m_known && (mr.rs1 == r)) || (mr.rs1_val == m_turn));
      i_m_rs2:       assert (!(m.valid && !w_fl && m_known && (mr.rs2 == r)) || (mr.rs2_val == m_turn));
      i_no_load_use: assert (!(e.valid && m_r && (m.cls == rvp_pkg::CLS_LOAD) && ((e.rs1 == r) || (e.rs2 == r))));
      i_e_op1:       assert (!(e.valid && !m_fl && !w_fl && !m_r && !w_r && r_known && (e.rs1 == r)) || (e.op1 == r_val));
      i_e_op2:       assert (!(e.valid && !m_fl && !w_fl && !m_r && !w_r && r_known && (e.rs2 == r)) || (e.op2 == r_val));
      // An instruction behind one that will flush is dropped, and its operands may be wrong.
      p_ex_rs1:      assert (!(e.valid && !m_fl && !w_fl && e_known && (e.rs1 == r)) || (\dut.ex_rs1_val == e_turn));
      p_ex_rs2:      assert (!(e.valid && !m_fl && !w_fl && e_known && (e.rs2 == r)) || (\dut.ex_rs2_val == e_turn));
      i_e_own1:      assert (!(e.valid && !m_fl && !w_fl && e_known && (e.rs1 == r) &&
                               !\dut.fwd1_mem_q && !\dut.fwd1_wb_q ) || (e.op1 == e_turn));
      i_e_own2:      assert (!(e.valid && !m_fl && !w_fl && e_known && (e.rs2 == r) &&
                               !\dut.fwd2_mem_q && !\dut.fwd2_wb_q ) || (e.op2 == e_turn));
      // Section 8.4: when an instruction leaves ID while WB writes a register it reads, the
      // operand stored is the value written.
      p_id_wb1:      assert (!(\dut.id_adv && w_r && !w_fl && (\dut.id_rs1 == r)) || (\dut.rf_rdata1 == rvfi_rd_wdata));
      p_id_wb2:      assert (!(\dut.id_adv && w_r && !w_fl && (\dut.id_rs2 == r)) || (\dut.rf_rdata2 == rvfi_rd_wdata));
    end
  end
`endif

`ifdef PROPS_PC
  // --- PC chain -------------------------------------------------------------------------------
  // p_pc: the PC of every record is the next PC of the record before it, and that of the first
  // record is RESET_PC. This is "pc_fwd" without its bound. p_irq_pc: an interrupt entry saves
  // exactly the PC that the next record would have had, and the record after it is the one at
  // the vector. Together: no instruction is lost or executed twice around an interrupt.
  // p_order: records are numbered without a gap.
  logic [31:0] c_next;
  logic [63:0] c_order;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      c_next  <= RESET_PC;
      c_order <= '0;
    end else if (rvfi_valid) begin
      c_next  <= rvfi_pc_wdata;
      c_order <= c_order + 64'd1;
    end else if (rvfi_ext_irq_valid) begin
      c_next  <= {rvfi_csr_mtvec_rdata[31:2], 2'b00};
    end
  end

  // The PC the program order gives to the instruction in MEM, in EX and at the FIFO head. It
  // means something only while no older instruction is going to flush.
  logic [31:2] c_mem, c_ex, c_id;
  logic        e_ct_ok;            // EX holds a transfer to an aligned target
  assign e_ct_ok = \dut.ex_ct_taken && !\dut.ex_target [1];
  assign c_mem   = w.valid ? wr.next_pc : c_next[31:2];
  assign c_ex    = m.valid ? mr.next_pc : c_mem;
  assign c_id    = !e.valid ? c_ex : e_ct_ok ? \dut.ex_target [31:2] : e.pc + 30'd1;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_pc:       assert (!rvfi_valid || (rvfi_pc_rdata == c_next));
      p_irq_pc:   assert (!rvfi_ext_irq_valid || (!rvfi_valid && (rvfi_csr_mepc_wdata == c_next)));
      p_order:    assert (!rvfi_valid || (rvfi_order == c_order));
      i_order:    assert (\dut.u_rvfi.order_q == c_order);
      i_c_align:  assert (c_next[1:0] == 2'b00);
      i_m_pc:     assert (!(m.valid && !w_fl) || (m.pc == c_mem));
      i_e_pc:     assert (!(e.valid && !w_fl && !m_fl) || (e.pc == c_ex));
      // Unless EX redirects now, the FIFO holds what comes next. Without a target buffer EX does that for
      // every aligned transfer; with one, whenever IF went somewhere else.
      i_id_pc:    assert (w_fl || m_fl || e_fl || \dut.redirect ||
                          (\dut.ex_ct_taken && \dut.ex_target [1]) || (f_head_pc == c_id));
    end
  end
  (* hierconn *) wire [63:0] \dut.u_rvfi.order_q ;
`endif

`ifdef PROPS_INSN
  // --- Fetched words --------------------------------------------------------------------------
  // p_insn: if the memory answers every request for an arbitrary word address with one fixed
  // word, every record with that PC shows that word. p_ferr: if it always answers with an
  // error, every record with that PC is a trap that shows the word 0 and reports a fetch
  // fault. This is "bus_imem" and "bus_imem_fault" without their bound.
  (* anyconst *) logic [31:2] a_addr;
  (* anyconst *) logic [31:0] a_word;
  (* anyconst *) logic        a_err;
  logic [31:0] a_seen;
  assign a_seen = a_err ? 32'd0 : a_word;

  always @(posedge clk_i) begin
    if (rst_ni && imem_rsp_valid && (f_out != '0) && (\dut.u_fetch.a_out_addr_q [29:0] == a_addr)) begin
      m_word: assume ((imem_rsp_err == a_err) && (a_err || (imem_rsp_rdata == a_word)));
    end
  end

  for (genvar i = 0; i < FETCH_DEPTH; i++) begin : g_fifo
    always @(posedge clk_i) begin
      if (rst_ni) i_fifo_word: assert (!((CW'(i) < f_count) && (pc_at(CW'(i), f_head_pc, \dut.u_fetch.jump_q , f_jump_pos,
                                                                           \dut.u_fetch.jump_pc_q ) == a_addr)) ||
        ((\dut.u_fetch.word_q [32*i +: 32] == a_seen) && (\dut.u_fetch.err_q [i] == a_err)));
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_insn:   assert (!(rvfi_valid && (rvfi_pc_rdata == {a_addr, 2'b00})) || (rvfi_insn == a_seen));
      p_ferr:   assert (!(rvfi_valid && (rvfi_pc_rdata == {a_addr, 2'b00}) && a_err) ||
                        (rvfi_trap && rvfi_mem_fault && (rvfi_mem_fault_rmask == '0) && (rvfi_mem_fault_wmask == '0)));
      p_nferr:  assert (!(rvfi_valid && (rvfi_pc_rdata == {a_addr, 2'b00}) && !a_err) ||
                        !rvfi_mem_fault || (rvfi_mem_fault_rmask != '0) || (rvfi_mem_fault_wmask != '0));
      i_e_word: assert (!(e.valid && (e.pc == a_addr)) || ((er_insn == a_seen) &&
                        (e_irq || (a_err == ((e.ctrl.cls == rvp_pkg::CLS_EXC) && (e.cause == rvp_pkg::CAUSE_INSN_FAULT))))));
      i_m_word: assert (!(m.valid && (m.pc == a_addr)) || ((mr.insn == a_seen) &&
                        (m_irq || (a_err == ((m.cls == rvp_pkg::CLS_EXC) && (m.cause == rvp_pkg::CAUSE_INSN_FAULT))))));
      i_w_word: assert (!(w.valid && (w.pc == a_addr)) || ((wr.insn == a_seen) &&
                        (w_irq || (a_err == ((w.cls == rvp_pkg::CLS_EXC) && (w.cause == rvp_pkg::CAUSE_INSN_FAULT))))));
    end
  end
`endif

`ifdef PROPS_BUS
  // --- Data requests and records, one for one (rule S1) ---------------------------------------
  // WB follows MEM by one cycle and MEM ends with the response, so the correspondence can be
  // stated cycle by cycle: in the cycle after each response there is a record that shows
  // exactly that access (p_bus_rec), and in every other cycle a record shows none (p_bus_only).
  // Because every request gets one response and at most one is outstanding, no request lacks a
  // record, no record lacks a request, and the order is the same.
  logic        d_done_q, d_err_q;  // a response arrived in the last cycle
  logic [31:0] d_rdata_q;
  logic [31:0] d_addr_q, d_wdata_q;          // the request it answered, or the one outstanding
  logic [3:0]  d_strb_q;
  logic        d_we_q;
  logic [31:0] x_addr_q, x_wdata_q;          // the same, one cycle later
  logic [3:0]  x_strb_q;
  logic        x_we_q;
  logic [31:0] x_lanes;

  assign x_lanes = {{8{x_strb_q[3]}}, {8{x_strb_q[2]}}, {8{x_strb_q[1]}}, {8{x_strb_q[0]}}};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      d_done_q <= 1'b0;
      {d_err_q, d_rdata_q, d_addr_q, d_wdata_q, d_strb_q, d_we_q} <= '0;
      {x_addr_q, x_wdata_q, x_strb_q, x_we_q} <= '0;
    end else begin
      d_done_q  <= dmem_rsp_valid && (d_out != 8'd0);
      d_err_q   <= dmem_rsp_err;
      d_rdata_q <= dmem_rsp_rdata;
      if (dmem_req_valid && dmem_req_ready) begin
        {d_addr_q, d_wdata_q, d_strb_q, d_we_q} <= {dmem_req_addr, dmem_req_wdata, dmem_req_strb, dmem_req_we};
      end
      if (dmem_rsp_valid) {x_addr_q, x_wdata_q, x_strb_q, x_we_q} <= {d_addr_q, d_wdata_q, d_strb_q, d_we_q};
    end
  end

  logic no_access;
  assign no_access = (rvfi_mem_rmask == '0) && (rvfi_mem_wmask == '0) &&
                     (rvfi_mem_fault_rmask == '0) && (rvfi_mem_fault_wmask == '0);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_bus_rec:   assert (!d_done_q || (rvfi_valid && (rvfi_trap == d_err_q) && (rvfi_mem_fault == d_err_q) &&
                           (rvfi_mem_addr == {x_addr_q[31:2], 2'b00}) &&
                           (rvfi_mem_rmask       == ((!d_err_q && !x_we_q) ? x_strb_q : 4'd0)) &&
                           (rvfi_mem_wmask       == ((!d_err_q &&  x_we_q) ? x_strb_q : 4'd0)) &&
                           (rvfi_mem_fault_rmask == (( d_err_q && !x_we_q) ? x_strb_q : 4'd0)) &&
                           (rvfi_mem_fault_wmask == (( d_err_q &&  x_we_q) ? x_strb_q : 4'd0))));
      p_bus_wdata: assert (!(d_done_q && x_we_q) || (rvfi_mem_wdata == x_wdata_q));
      p_bus_rdata: assert (!(d_done_q && !d_err_q && !x_we_q) || (rvfi_mem_rdata == (d_rdata_q & x_lanes)));
      p_bus_only:  assert (d_done_q || !rvfi_valid || no_access);
      p_strb:      assert (!dmem_req_valid || (dmem_req_strb != 4'd0));
      i_d_strb:    assert (!m_mem || (d_strb_q != 4'd0));
      i_m_access:  assert (!m_mem || ((mr.addr == d_addr_q[31:2]) && (d_we_q == (m.cls == rvp_pkg::CLS_STORE)) &&
                           (mr.rmask == (d_we_q ? 4'd0 : d_strb_q)) && (mr.wmask == (d_we_q ? d_strb_q : 4'd0)) &&
                           (!d_we_q || (mr.wdata == d_wdata_q))));
      i_m_none:    assert (!(m.valid && !m_mem) || ((mr.rmask == '0) && (mr.wmask == '0) &&
                           !((m.cls == rvp_pkg::CLS_EXC) && ((m.cause == rvp_pkg::CAUSE_LOAD_FAULT) ||
                                                             (m.cause == rvp_pkg::CAUSE_STORE_FAULT)))));
      i_e_cause:   assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_EXC)) ||
                           ((e.cause == rvp_pkg::CAUSE_INSN_FAULT) || (e.cause == rvp_pkg::CAUSE_ILLEGAL) ||
                            (e.cause == rvp_pkg::CAUSE_BREAKPOINT) || (e.cause == rvp_pkg::CAUSE_ECALL_M)));
      i_w_access:  assert (!(w.valid && !d_done_q) || ((wr.rmask == '0) && (wr.wmask == '0)));
    end
  end
`endif

`ifdef PROPS_TRAP
  // --- What may retire without a trap ---------------------------------------------------------
  // p_complete: a word that is not an instruction of this configuration never retires without
  // a trap. The list is written from sections 3.1 and 3.2 and does not use the decoder. For
  // TINY it contains the rule on x16 to x31. ECALL and EBREAK are not on it: they always trap.
  function automatic logic csr_there(input logic [11:0] a);
    csr_there = (a == 12'h300) || (a == 12'h301) || (a == 12'h304) || (a == 12'h305) || (a == 12'h310) ||
                (a == 12'h320) || ((a >= 12'h323) && (a <= 12'h33F)) || ((a >= 12'h340) && (a <= 12'h344)) ||
                (a == 12'hB00) || ((a >= 12'hB02) && (a <= 12'hB1F)) || (a == 12'hB80) ||
                ((a >= 12'hB82) && (a <= 12'hB9F)) || ((a >= 12'hF11) && (a <= 12'hF15));
  endfunction
  function automatic logic is_csr(input logic [31:0] i);
    is_csr = (i[6:0] == 7'b1110011) && (i[13:12] != 2'd0);
  endfunction
  function automatic logic csr_writes(input logic [31:0] i);
    csr_writes = (i[13:12] == 2'd1) || (i[19:15] != 5'd0);
  endfunction
  function automatic logic is_env(input logic [31:0] i);
    is_env = (i == 32'h0000_0073) || (i == 32'h0010_0073);
  endfunction
  function automatic logic supported(input logic [31:0] i);
    logic [2:0] f3;
    logic       reads2, reads1, writes;
    f3 = i[14:12];
    supported = 1'b0;
    case (i[6:0])
      7'b0110111, 7'b0010111, 7'b1101111: supported = 1'b1;                                // LUI AUIPC JAL
      7'b1100111: supported = (f3 == 3'd0);                                                // JALR
      7'b1100011: supported = (f3 != 3'd2) && (f3 != 3'd3);                                // branches
      7'b0000011: supported = (f3 != 3'd3) && (f3 != 3'd6) && (f3 != 3'd7);                // loads
      7'b0100011: supported = (f3 <= 3'd2);                                                // stores
      7'b0010011: supported = (f3 == 3'd1) ? (i[31:25] == 7'd0) :
                              (f3 == 3'd5) ? ((i[31:25] == 7'd0) || (i[31:25] == 7'b0100000)) : 1'b1;
      7'b0110011: supported = (i[31:25] == 7'd0) ||
                              (EXT_M && (i[31:25] == 7'd1)) ||                             // M extension
                              ((i[31:25] == 7'b0100000) && ((f3 == 3'd0) || (f3 == 3'd5)));
      7'b0001111: supported = (f3 <= 3'd1);                                                // FENCE FENCE.I
      7'b1110011: supported = is_csr(i) ? (csr_there(i[31:20]) && !(csr_writes(i) && (i[31:28] == 4'hF))) :
                              ((i == 32'h3020_0073) || (i == 32'h1050_0073));              // MRET WFI
      default:    supported = 1'b0;
    endcase
    reads2 = (i[6:0] == 7'b0110011) || (i[6:0] == 7'b0100011) || (i[6:0] == 7'b1100011);
    reads1 = reads2 || (i[6:0] == 7'b0010011) || (i[6:0] == 7'b0000011) || (i[6:0] == 7'b1100111) ||
             (is_csr(i) && !i[14]);
    writes = (i[6:0] != 7'b0100011) && (i[6:0] != 7'b1100011) && (i[6:0] != 7'b0001111);
    if (RV32E && ((reads2 && i[24]) || (reads1 && i[19]) || (writes && i[11]))) supported = 1'b0;
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_complete:  assert (!rvfi_valid || rvfi_trap || supported(rvfi_insn));
      p_trap_rd:   assert (!(rvfi_valid && rvfi_trap) || (rvfi_rd_addr == 5'd0));
      p_intr:      assert (!rvfi_valid || (rvfi_intr == t_last));
      i_e_support: assert (!e.valid || e_irq || supported(er_insn) ||
                           ((e.ctrl.cls == rvp_pkg::CLS_EXC) &&
                            ((e.cause == rvp_pkg::CAUSE_INSN_FAULT) ||
                             (e.cause == (is_env(er_insn) ? (er_insn[20] ? rvp_pkg::CAUSE_BREAKPOINT : rvp_pkg::CAUSE_ECALL_M)
                                                          : rvp_pkg::CAUSE_ILLEGAL)))));
      i_e_illegal: assert (!(e.valid && supported(er_insn)) || (e.ctrl.cls != rvp_pkg::CLS_EXC));
      i_m_support: assert (!m.valid || supported(mr.insn) || m_irq || (m.cls == rvp_pkg::CLS_EXC));
      i_w_support: assert (!w.valid || supported(wr.insn) || w_irq || (w.cls == rvp_pkg::CLS_EXC));
      // p_illegal: cause 2 goes with exactly the words that are not supported, are not ECALL or
      // EBREAK and were fetched without an error.
      p_illegal_w: assert (!(w.valid && (w.cls == rvp_pkg::CLS_EXC) && (w.cause == rvp_pkg::CAUSE_ILLEGAL)) ||
                           (!supported(wr.insn) && !is_env(wr.insn)));
      i_illegal_m: assert (!(m.valid && (m.cls == rvp_pkg::CLS_EXC) && (m.cause == rvp_pkg::CAUSE_ILLEGAL)) ||
                           (!supported(mr.insn) && !is_env(mr.insn)));
    end
  end

  // FENCE and FENCE.I, which riscv-formal has no model for. p_fence: they write no register,
  // access no memory and continue at pc + 4. p_fencei: in the cycle after FENCE.I commits,
  // the pipeline and the FIFO are empty and the only fetch whose response will be kept is one
  // first presented in the commit cycle or later, so everything after it is fetched after it.
  function automatic logic is_fence(input logic [31:0] i);
    is_fence = (i[6:0] == 7'b0001111) && (i[14:12] <= 3'd1);
  endfunction
  logic fi_q, fi_new_q;            // FENCE.I committed in the last cycle; a new request went out then

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fi_q     <= 1'b0;
      fi_new_q <= 1'b0;
    end else begin
      fi_q     <= rvfi_valid && !rvfi_trap && is_fence(rvfi_insn) && rvfi_insn[12];
      fi_new_q <= imem_req_valid && imem_req_ready && !\dut.u_fetch.held_q ;
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_fence:   assert (!(rvfi_valid && !rvfi_trap && is_fence(rvfi_insn)) ||
                         ((rvfi_rd_addr == 5'd0) && no_access && (rvfi_pc_wdata == rvfi_pc_rdata + 32'd4)));
      p_fencei:  assert (!fi_q || (!e.valid && !m.valid && !w.valid && (f_count == '0) &&
                                   (8'(f_out) - 8'(f_disc) == 8'(fi_new_q))));
      i_e_fence: assert (!(e.valid && is_fence(er_insn)) || (e.ctrl.cls == rvp_pkg::CLS_EXC) || e_irq ||
                         ((e.ctrl.cls == (er_insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (e.rd == 5'd0) && (e.ctrl.ct == rvp_pkg::CT_NONE)));
      i_m_fence: assert (!(m.valid && is_fence(mr.insn)) || (m.cls == rvp_pkg::CLS_EXC) || m_irq ||
                         ((m.cls == (mr.insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (m.rd == 5'd0) && (mr.next_pc == m.pc + 30'd1)));
      i_w_fence: assert (!(w.valid && is_fence(wr.insn)) || (w.cls == rvp_pkg::CLS_EXC) || w_irq ||
                         ((w.cls == (wr.insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (w.rd == 5'd0) && (wr.next_pc == w.pc + 30'd1)));
    end
  end

  logic t_last;                    // the last event was a trap entry of either kind
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                 t_last <= 1'b0;
    else if (rvfi_valid)         t_last <= rvfi_trap;
    else if (rvfi_ext_irq_valid) t_last <= 1'b1;
  end
  (* hierconn *) wire \dut.u_rvfi.intr_q ;
  always @(posedge clk_i) if (rst_ni) i_intr: assert (\dut.u_rvfi.intr_q == t_last);
`endif

`ifdef PROPS_CSR
  // --- CSR state, exceptions and interrupts against a reference model -------------------------
  // The model below holds the CSR state of section 3.2 and changes it on every record and every
  // interrupt entry as sections 3.2 to 3.4 say. It sees the instruction word, the PC, the
  // operand and the fault flags of the record, and the interrupt inputs; it does not look into
  // the core. p_s_*: the core's state equals the model's in every cycle, so every CSR read and
  // every effect of a write, a trap entry and MRET is the specified one. p_n_*, p_rd: each
  // record shows the change its instruction made and the value it read.
  logic        s_mie, s_mpie, n_mie, n_mpie;               // mstatus
  logic [2:0]  s_en, n_en, s_ip;                           // external, timer, software
  logic [31:2] s_tvec, n_tvec, s_epc, n_epc;
  logic [31:0] s_scratch, n_scratch, s_tval, n_tval;
  logic [5:0]  s_cause, n_cause;                           // interrupt, code
  logic        s_cy, n_cy, s_ir, n_ir;                     // mcountinhibit
  logic [63:0] s_cycle, n_cycle, s_inst, n_inst;
  logic        s_wr_cycle, s_wr_inst;                      // this record writes the counter

  logic [31:0] s_old, s_opnd, s_new;
  logic [11:0] s_addr;
  assign s_addr = rvfi_insn[31:20];

  always @* begin
    s_old = 32'd0;                                         // the many registers that read 0
    case (s_addr)
      12'h300: s_old = 32'h0000_1800 + (s_mpie ? 32'd128 : 32'd0) + (s_mie ? 32'd8 : 32'd0);
      12'h301: s_old = 32'h4000_0000 + (RV32E ? 32'h10 : 32'h100) + (EXT_M ? 32'h1000 : 32'd0);
      12'h304: s_old = (s_en[2] ? 32'd2048 : 32'd0) + (s_en[1] ? 32'd128 : 32'd0) + (s_en[0] ? 32'd8 : 32'd0);
      12'h305: s_old = {s_tvec, 2'b00};
      12'h320: s_old = (s_ir ? 32'd4 : 32'd0) + (s_cy ? 32'd1 : 32'd0);
      12'h340: s_old = s_scratch;
      12'h341: s_old = {s_epc, 2'b00};
      12'h342: s_old = {s_cause[5], 26'd0, s_cause[4:0]};
      12'h343: s_old = s_tval;
      12'h344: s_old = (s_ip[2] ? 32'd2048 : 32'd0) + (s_ip[1] ? 32'd128 : 32'd0) + (s_ip[0] ? 32'd8 : 32'd0);
      12'hB00: s_old = s_cycle[31:0];
      12'hB80: s_old = s_cycle[63:32];
      12'hB02: s_old = s_inst[31:0];
      12'hB82: s_old = s_inst[63:32];
      12'hF13: s_old = 32'd1;
      default: ;
    endcase
    s_opnd = rvfi_insn[14] ? 32'(rvfi_insn[19:15]) : (rvfi_insn[19:15] == 5'd0) ? 32'd0 : rvfi_rs1_rdata;
    s_new  = (rvfi_insn[13:12] == 2'd1) ? s_opnd :
             (rvfi_insn[13:12] == 2'd2) ? (s_old | s_opnd) : (s_old & ~s_opnd);
  end

  // The cause and mtval that section 3.3 gives a record that traps.
  function automatic logic [31:0] data_addr(input logic [31:0] i, input logic [31:0] rs1);
    data_addr = rs1 + (i[5] ? {{20{i[31]}}, i[31:25], i[11:7]} : {{20{i[31]}}, i[31:20]});
  endfunction
  function automatic logic [31:0] ct_target(input logic [31:0] i, input logic [31:0] pc, input logic [31:0] rs1);
    ct_target = !i[2] ? pc  + {{20{i[31]}}, i[7], i[30:25], i[11:8], 1'b0} :
                i[3]  ? pc  + {{12{i[31]}}, i[19:12], i[20], i[30:21], 1'b0} :
                        ((rs1 + {{20{i[31]}}, i[31:20]}) & 32'hFFFF_FFFE);
  endfunction
  function automatic logic is_ct(input logic [31:0] i);
    is_ct = (i[6:5] == 2'b11) && (i[6:0] != 7'b1110011);
  endfunction
  function automatic logic is_data(input logic [31:0] i);
    is_data = (i[6:0] == 7'b0000011) || (i[6:0] == 7'b0100011);
  endfunction
  logic [4:0]  t_cause;
  logic [31:0] t_val, t_rs1;
  assign t_rs1 = (rvfi_insn[19:15] == 5'd0) ? 32'd0 : rvfi_rs1_rdata;
  always @* begin
    if (rvfi_mem_fault && (rvfi_mem_fault_rmask == 4'd0) && (rvfi_mem_fault_wmask == 4'd0)) begin
      t_cause = 5'd1;  t_val = rvfi_pc_rdata;
    end else if (rvfi_insn == 32'h0000_0073) begin
      t_cause = 5'd11; t_val = 32'd0;
    end else if (rvfi_insn == 32'h0010_0073) begin
      t_cause = 5'd3;  t_val = rvfi_pc_rdata;
    end else if (!supported(rvfi_insn)) begin
      t_cause = 5'd2;  t_val = rvfi_insn;
    end else if (rvfi_insn[6]) begin
      t_cause = 5'd0;  t_val = ct_target(rvfi_insn, rvfi_pc_rdata, t_rs1);
    end else begin
      t_cause = (rvfi_insn[5] ? 5'd6 : 5'd4) + (rvfi_mem_fault ? 5'd1 : 5'd0);
      t_val   = data_addr(rvfi_insn, t_rs1);
    end
  end

  logic ct_bit1, misaligned;
  logic [31:0] t_target, t_addr;
  assign t_target   = ct_target(rvfi_insn, rvfi_pc_rdata, t_rs1);
  assign t_addr     = data_addr(rvfi_insn, t_rs1);
  assign ct_bit1    = t_target[1];
  assign misaligned = (rvfi_insn[13:12] == 2'd1) ? t_addr[0] : (rvfi_insn[13:12] == 2'd2) && (t_addr[1:0] != 2'd0);

  always @* begin
    {n_mie, n_mpie, n_en, n_tvec, n_epc} = {s_mie, s_mpie, s_en, s_tvec, s_epc};
    {n_scratch, n_tval, n_cause, n_cy, n_ir} = {s_scratch, s_tval, s_cause, s_cy, s_ir};
    n_cycle = s_cy ? s_cycle : s_cycle + 64'd1;
    n_inst  = (rvfi_valid && !rvfi_trap && !s_ir) ? s_inst + 64'd1 : s_inst;
    s_wr_cycle = 1'b0;
    s_wr_inst  = 1'b0;
    if (rvfi_ext_irq_valid || (rvfi_valid && rvfi_trap)) begin
      n_mpie  = s_mie;
      n_mie   = 1'b0;
      n_epc   = rvfi_pc_rdata[31:2];
      n_cause = rvfi_ext_irq_valid ? {1'b1, rvfi_ext_irq_cause} : {1'b0, t_cause};
      n_tval  = rvfi_ext_irq_valid ? 32'd0 : t_val;
    end else if (rvfi_valid && (rvfi_insn == 32'h3020_0073)) begin
      n_mie  = s_mpie;
      n_mpie = 1'b1;
    end else if (rvfi_valid && is_csr(rvfi_insn) && csr_writes(rvfi_insn)) begin
      case (s_addr)
        12'h300: {n_mpie, n_mie} = {s_new[7], s_new[3]};
        12'h304: n_en      = {s_new[11], s_new[7], s_new[3]};
        12'h305: n_tvec    = s_new[31:2];
        12'h320: {n_ir, n_cy} = {s_new[2], s_new[0]};
        12'h340: n_scratch = s_new;
        12'h341: n_epc     = s_new[31:2];
        12'h342: n_cause   = {s_new[31], s_new[4:0]};
        12'h343: n_tval    = s_new;
        12'hB00: begin n_cycle = {s_cycle[63:32], s_new}; s_wr_cycle = 1'b1; end
        12'hB80: begin n_cycle = {s_new, s_cycle[31:0]};  s_wr_cycle = 1'b1; end
        12'hB02: begin n_inst  = {s_inst[63:32], s_new};  s_wr_inst  = 1'b1; end
        12'hB82: begin n_inst  = {s_new, s_inst[31:0]};   s_wr_inst  = 1'b1; end
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {s_mie, s_mpie, s_en, s_tvec, s_epc, s_ip} <= '0;
      {s_scratch, s_tval, s_cause, s_cy, s_ir}   <= '0;
      {s_cycle, s_inst} <= '0;
    end else begin
      {s_mie, s_mpie, s_en, s_tvec, s_epc}     <= {n_mie, n_mpie, n_en, n_tvec, n_epc};
      {s_scratch, s_tval, s_cause, s_cy, s_ir} <= {n_scratch, n_tval, n_cause, n_cy, n_ir};
      {s_cycle, s_inst} <= {n_cycle, n_inst};
      s_ip <= {irq_ext, irq_timer, irq_soft};
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_s_mstatus:  assert (rvfi_csr_mstatus_rdata  == {19'd0, 2'b11, 3'd0, s_mpie, 3'd0, s_mie, 3'd0});
      p_s_misa:     assert (rvfi_csr_misa_rdata     == 32'h4000_0000 + (RV32E ? 32'h10 : 32'h100) + (EXT_M ? 32'h1000 : 32'd0));
      p_s_mie:      assert (rvfi_csr_mie_rdata      == {20'd0, s_en[2], 3'd0, s_en[1], 3'd0, s_en[0], 3'd0});
      p_s_mip:      assert (rvfi_csr_mip_rdata      == {20'd0, s_ip[2], 3'd0, s_ip[1], 3'd0, s_ip[0], 3'd0});
      p_s_mtvec:    assert (rvfi_csr_mtvec_rdata    == {s_tvec, 2'b00});
      p_s_mscratch: assert (rvfi_csr_mscratch_rdata == s_scratch);
      p_s_mepc:     assert (rvfi_csr_mepc_rdata     == {s_epc, 2'b00});
      p_s_mcause:   assert (rvfi_csr_mcause_rdata   == {s_cause[5], 26'd0, s_cause[4:0]});
      p_s_mtval:    assert (rvfi_csr_mtval_rdata    == s_tval);
      p_s_inhibit:  assert (rvfi_csr_mcountinhibit_rdata == {29'd0, s_ir, 1'b0, s_cy});
      p_s_mcycle:   assert (rvfi_csr_mcycle_rdata   == s_cycle);
      p_s_minstret: assert (rvfi_csr_minstret_rdata == s_inst);
      if (rvfi_valid) begin
        p_n_mstatus:  assert (rvfi_csr_mstatus_wdata  == {19'd0, 2'b11, 3'd0, n_mpie, 3'd0, n_mie, 3'd0});
        p_n_misa_mip: assert ((rvfi_csr_misa_wdata == rvfi_csr_misa_rdata) && (rvfi_csr_mip_wdata == rvfi_csr_mip_rdata));
        p_n_mie:      assert (rvfi_csr_mie_wdata      == {20'd0, n_en[2], 3'd0, n_en[1], 3'd0, n_en[0], 3'd0});
        p_n_mtvec:    assert (rvfi_csr_mtvec_wdata    == {n_tvec, 2'b00});
        p_n_mscratch: assert (rvfi_csr_mscratch_wdata == n_scratch);
        p_n_mepc:     assert (rvfi_csr_mepc_wdata     == {n_epc, 2'b00});
        p_n_mcause:   assert (rvfi_csr_mcause_wdata   == {n_cause[5], 26'd0, n_cause[4:0]});
        p_n_mtval:    assert (rvfi_csr_mtval_wdata    == n_tval);
        p_n_inhibit:  assert (rvfi_csr_mcountinhibit_wdata == {29'd0, n_ir, 1'b0, n_cy});
        p_n_mcycle:   assert (rvfi_csr_mcycle_wdata   == (s_wr_cycle ? n_cycle : s_cycle));
        p_n_minstret: assert (rvfi_csr_minstret_wdata == (s_wr_inst ? n_inst : s_inst));
        // The value read. A trapping one writes no register (p_trap_rd).
        p_rd:         assert (!(is_csr(rvfi_insn) && !rvfi_trap) ||
                              ((rvfi_rd_addr == rvfi_insn[11:7]) &&
                               (rvfi_rd_wdata == ((rvfi_insn[11:7] == 5'd0) ? 32'd0 : s_old))));
        // Where execution goes on. The record after it is p_pc's business.
        p_vector:     assert (!rvfi_trap || (rvfi_pc_wdata == {s_tvec, 2'b00}));
        p_mret:       assert (rvfi_trap || (rvfi_insn != 32'h3020_0073) ||
                              ((rvfi_pc_wdata == {s_epc, 2'b00}) && (rvfi_rd_addr == 5'd0) && no_access));
        p_plain:      assert (rvfi_trap || !(is_csr(rvfi_insn) || (rvfi_insn == 32'h1050_0073)) ||
                              ((rvfi_pc_wdata == rvfi_pc_rdata + 32'd4) && no_access &&
                               ((rvfi_insn != 32'h1050_0073) || (rvfi_rd_addr == 5'd0))));
        p_env:        assert (!is_env(rvfi_insn) || rvfi_trap);
        // Only a misaligned target or data address or a bus error makes a supported instruction
        // trap. So a write to a register that ignores writes does not.
        p_no_trap:    assert (!(rvfi_trap && supported(rvfi_insn) && !rvfi_mem_fault) ||
                              (is_ct(rvfi_insn) && ct_bit1) || (is_data(rvfi_insn) && misaligned));
      end
    end
  end

  // What the class and the fields of an instruction in EX, MEM and WB have to do with its word.
  function automatic logic [2:0] cls_of(input logic [31:0] i);
    cls_of = (i[6:0] == 7'b0000011) ? rvp_pkg::CLS_LOAD : (i[6:0] == 7'b0100011) ? rvp_pkg::CLS_STORE :
             is_csr(i) ? rvp_pkg::CLS_CSR : (i == 32'h3020_0073) ? rvp_pkg::CLS_MRET :
             ((i[6:0] == 7'b0001111) && i[12]) ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY;
  endfunction
  function automatic logic [1:0] csr_op_of(input logic [31:0] i);
    csr_op_of = !csr_writes(i) ? 2'd0 : i[13:12];
  endfunction
  // Fits a carrier's cause and mtval field to its instruction. A data access fault is only
  // known in WB.
  function automatic logic exc_fits(input logic [31:0] i, input logic [31:0] pc, input logic [31:0] rs1,
                                    input logic [4:0] cause, input logic [31:0] val, input logic access);
    logic mis;
    mis = (i[13:12] == 2'd1) ? val[0] : (i[13:12] == 2'd2) && (val[1:0] != 2'd0);
    case (cause)
      5'd0:    exc_fits = is_ct(i) && supported(i) && (val == ct_target(i, pc, rs1)) && val[1] && !access;
      5'd1:    exc_fits = (i == 32'd0) && !access;
      5'd2:    exc_fits = !supported(i) && !is_env(i) && (val == i) && !access;
      5'd3:    exc_fits = (i == 32'h0010_0073) && !access;
      5'd4:    exc_fits = (i[6:0] == 7'b0000011) && supported(i) && (val == data_addr(i, rs1)) && mis && !access;
      5'd5:    exc_fits = (i[6:0] == 7'b0000011) && supported(i) && (val == data_addr(i, rs1)) && access;
      5'd6:    exc_fits = (i[6:0] == 7'b0100011) && supported(i) && (val == data_addr(i, rs1)) && mis && !access;
      5'd7:    exc_fits = (i[6:0] == 7'b0100011) && supported(i) && (val == data_addr(i, rs1)) && access;
      5'd11:   exc_fits = (i == 32'h0000_0073) && !access;
      default: exc_fits = 1'b0;
    endcase
  endfunction
  function automatic logic [31:0] rs1_of(input logic [31:0] i, input logic [31:0] v);
    rs1_of = (i[19:15] == 5'd0) ? 32'd0 : v;
  endfunction

  logic e_plain, m_plain, w_plain;      // neither kind of carrier
  assign e_plain = e.valid && !e_irq && (e.ctrl.cls != rvp_pkg::CLS_EXC);
  assign m_plain = m.valid && !m_irq && (m.cls != rvp_pkg::CLS_EXC);
  assign w_plain = w.valid && !w_irq && (w.cls != rvp_pkg::CLS_EXC);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_e_cls:   assert (!e_plain || (e.ctrl.cls == cls_of(er_insn)));
      i_m_cls:   assert (!m_plain || (m.cls == cls_of(mr.insn)));
      i_w_cls:   assert (!w_plain || (w.cls == cls_of(wr.insn)));
      i_e_rd:    assert (!(e_plain && is_csr(er_insn)) || (e.rd == er_insn[11:7]));
      i_m_rd:    assert (!(m_plain && is_csr(mr.insn)) || (m.rd == mr.insn[11:7]));
      i_w_rd:    assert (!(w_plain && is_csr(wr.insn)) || (w.rd == wr.insn[11:7]));
      i_e_nord:  assert (!(e_plain && (er_insn == 32'h1050_0073)) || (e.rd == 5'd0));
      i_m_nord:  assert (!(m_plain && (mr.insn == 32'h1050_0073)) || (m.rd == 5'd0));
      i_w_nord:  assert (!(w_plain && (wr.insn == 32'h1050_0073)) || (w.rd == 5'd0));
      i_e_ct:    assert (!e_plain || ((e.ctrl.ct != rvp_pkg::CT_NONE) == is_ct(er_insn)));
      i_e_ctk:   assert (!(e_plain && is_ct(er_insn)) ||
                         (e.ctrl.ct == (!er_insn[2] ? rvp_pkg::CT_BRANCH : er_insn[3] ? rvp_pkg::CT_JAL : rvp_pkg::CT_JALR)));
      // rs1 of what uses it here: loads, stores, JALR, and CSR instructions with a register
      i_e_rs1:   assert (!(e_plain && ((er_insn[6:0] == 7'b0000011) || (er_insn[6:0] == 7'b0100011) ||
                                       (er_insn[6:0] == 7'b1100111) || is_csr(er_insn))) ||
                         (e.rs1 == ((is_csr(er_insn) && er_insn[14]) ? 5'd0 : er_insn[19:15])));
      i_e_add:   assert (!(e_plain && ((er_insn[6:0] == 7'b0000011) || (er_insn[6:0] == 7'b0100011) || is_csr(er_insn))) ||
                         ((e.ctrl.alu_op == rvp_pkg::ALU_ADD) && (e.ctrl.opa_sel == rvp_pkg::OPA_RS1) &&
                          (e.ctrl.opb_sel == rvp_pkg::OPB_IMM) && !e.ctrl.md));
      i_e_imm:   assert (!e_plain ||
                         (e.imm + 32'd0 == (is_csr(er_insn) ? (er_insn[14] ? 32'(er_insn[19:15]) : 32'd0) :
                          ((er_insn[6:0] == 7'b0000011) || (er_insn[6:0] == 7'b0100011)) ? data_addr(er_insn, 32'd0) :
                          (er_insn[6:0] == 7'b1100111) ? {{20{er_insn[31]}}, er_insn[31:20]} :
                          is_ct(er_insn) ? ct_target(er_insn, {e.pc, 2'b00}, 32'd0) : e.imm)));
      i_e_size:  assert (!(e_plain && is_data(er_insn)) || (e.ctrl.funct3 == er_insn[14:12]));
      i_e_csr:   assert (!(e_plain && is_csr(er_insn)) ||
                         ((e.csr.addr == er_insn[31:20]) && (e.csr.op == csr_op_of(er_insn))));
      i_m_csr:   assert (!(m_plain && is_csr(mr.insn)) ||
                         ((m.csr.addr == mr.insn[31:20]) && (m.csr.op == csr_op_of(mr.insn)) &&
                          (m.result == (mr.insn[14] ? 32'(mr.insn[19:15]) : rs1_of(mr.insn, mr.rs1_val)))));
      i_w_csr:   assert (!(w_plain && is_csr(wr.insn)) ||
                         ((w.csr.addr == wr.insn[31:20]) && (w.csr.op == csr_op_of(wr.insn)) &&
                          (w.result == (wr.insn[14] ? 32'(wr.insn[19:15]) : rs1_of(wr.insn, wr.rs1_val)))));
      i_m_addr:  assert (!m_mem || (m.result == data_addr(mr.insn, rs1_of(mr.insn, mr.rs1_val))));
      i_m_next:  assert (!(m_plain && !is_ct(mr.insn)) || (mr.next_pc == m.pc + 30'd1));
      i_w_next:  assert (!(w_plain && !is_ct(wr.insn)) || (wr.next_pc == w.pc + 30'd1));
      // Exception carriers. In EX these are the ones from ID; their mtval is made from imm.
      i_e_exc:   assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_EXC)) ||
                         ((e.cause != 5'd0) && (e.rs1 == 5'd0) && (e.ctrl.alu_op == rvp_pkg::ALU_ADD) &&
                          (e.ctrl.opa_sel == rvp_pkg::OPA_RS1) && (e.ctrl.opb_sel == rvp_pkg::OPB_IMM) && !e.ctrl.md &&
                          exc_fits(er_insn, 32'd0, 32'd0, e.cause, e.imm, 1'b0)));
      i_m_exc:   assert (!(m.valid && (m.cls == rvp_pkg::CLS_EXC)) ||
                         (exc_fits(mr.insn, {m.pc, 2'b00}, rs1_of(mr.insn, mr.rs1_val), m.cause, m.result, 1'b0)));
      i_w_exc:   assert (!(w.valid && (w.cls == rvp_pkg::CLS_EXC)) ||
                         (exc_fits(wr.insn, {w.pc, 2'b00}, rs1_of(wr.insn, wr.rs1_val), w.cause, w.result,
                                   (wr.rmask != 4'd0) || (wr.wmask != 4'd0))));
    end
  end

  // Interrupts (section 3.4). p_irq: at the entry, the interrupt is enabled and was pending in
  // the cycle the decision was made, and no enabled one of higher priority was. The mip of that
  // cycle is recorded here, from the interrupt inputs, when an instruction leaves ID.
  // p_irq_next: if the event before was a CSR instruction or MRET and since the cycle after it
  // an interrupt has been requested without a break, no instruction completes: the next event
  // is the interrupt entry.
  (* hierconn *) wire \dut.ex_adv ;
  (* hierconn *) wire \dut.mem_wait ;
  logic [2:0] e_ip, m_ip, w_ip;
  logic       s_req, g_after, g_all;
  assign s_req = s_mie && ((s_en & s_ip) != 3'd0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {e_ip, m_ip, w_ip} <= '0;
      {g_after, g_all}   <= 2'b00;
    end else begin
      if (\dut.id_adv )    e_ip <= s_ip;
      if (\dut.ex_adv )    m_ip <= e_ip;
      if (!\dut.mem_wait ) w_ip <= m_ip;
      if (rvfi_valid || rvfi_ext_irq_valid) begin
        g_after <= rvfi_valid && !rvfi_trap && (is_csr(rvfi_insn) || (rvfi_insn == 32'h3020_0073));
        g_all   <= 1'b1;
      end else begin
        g_all   <= g_all && s_req;
      end
    end
  end

  function automatic logic irq_fits(input logic [4:0] cause, input logic [2:0] en, input logic [2:0] ip);
    case (cause)
      5'd11:   irq_fits = en[2] && ip[2];
      5'd3:    irq_fits = en[0] && ip[0] && !(en[2] && ip[2]);
      5'd7:    irq_fits = en[1] && ip[1] && !(en[2] && ip[2]) && !(en[0] && ip[0]);
      default: irq_fits = 1'b0;
    endcase
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_irq:      assert (!rvfi_ext_irq_valid || (s_mie && irq_fits(rvfi_ext_irq_cause, s_en, w_ip)));
      p_irq_mip:  assert (!rvfi_ext_irq_valid || (rvfi_ext_irq_mip == {20'd0, w_ip[2], 3'd0, w_ip[1], 3'd0, w_ip[0], 3'd0}));
      p_irq_next: assert (!(rvfi_valid && g_after && g_all && s_req));
      i_e_irq:    assert (!(e_irq && !m_fl && !w_fl) || (s_mie && irq_fits(e.cause, s_en, e_ip)));
      i_m_irq:    assert (!(m_irq && !w_fl) || (s_mie && irq_fits(m.cause, s_en, m_ip)));
      i_g_e:      assert (!(g_after && g_all && s_req && e.valid) || e_irq || m_fl || w_fl);
      i_g_m:      assert (!(g_after && g_all && s_req && m.valid) || m_irq);
      i_mip_e:    assert (\dut.u_rvfi.ex_mip_q  == {20'd0, e_ip[2], 3'd0, e_ip[1], 3'd0, e_ip[0], 3'd0});
      i_mip_m:    assert (\dut.u_rvfi.mem_mip_q == {20'd0, m_ip[2], 3'd0, m_ip[1], 3'd0, m_ip[0], 3'd0});
      i_mip_w:    assert (\dut.u_rvfi.wb_mip_q  == {20'd0, w_ip[2], 3'd0, w_ip[1], 3'd0, w_ip[0], 3'd0});
    end
  end
`ifdef PROPS_COVER_CSR
  // Reachability of what the properties above speak about.
  logic g_mret, g_req;                 // last event an MRET; a request was visible in the last cycle
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {g_mret, g_req} <= 2'b00;
    end else begin
      if (rvfi_valid || rvfi_ext_irq_valid) g_mret <= rvfi_valid && (rvfi_insn == 32'h3020_0073);
      g_req <= s_req && !rvfi_ext_irq_valid;
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      c_irq_ext:    cover (rvfi_ext_irq_valid && (rvfi_ext_irq_cause == 5'd11) && ((s_en & w_ip) == 3'b111));
      c_irq_soft:   cover (rvfi_ext_irq_valid && (rvfi_ext_irq_cause == 5'd3)  && ((s_en & w_ip) == 3'b011));
      c_irq_timer:  cover (rvfi_ext_irq_valid && (rvfi_ext_irq_cause == 5'd7));
      c_irq_after:  cover (rvfi_ext_irq_valid && g_after && g_all && !g_mret);
      c_irq_mret:   cover (rvfi_ext_irq_valid && g_after && g_all && g_mret);
      c_irq_gone:   cover (rvfi_ext_irq_valid && ((s_en & s_ip) == 3'd0));      // dropped after the decision
      c_req_gone:   cover (g_req && !s_req);                                    // dropped before it
      c_mret_mie:   cover (rvfi_valid && (rvfi_insn == 32'h3020_0073) && s_mpie && !s_mie);
      c_csr_absent: cover (rvfi_valid && !rvfi_trap && is_csr(rvfi_insn) && csr_writes(rvfi_insn) && (s_addr == 12'h310));
      c_csr_back:   cover (rvfi_valid && !rvfi_trap && is_csr(rvfi_insn) && (s_addr == 12'h340) && (rvfi_rd_wdata == 32'hA5C3_0F69));
      c_csr_ro:     cover (rvfi_valid && rvfi_trap && is_csr(rvfi_insn) && (s_addr == 12'hF13));
      c_exc_0:      cover (rvfi_valid && rvfi_trap && (t_cause == 5'd0));
      c_exc_3:      cover (rvfi_valid && rvfi_trap && (t_cause == 5'd3));
      c_exc_4:      cover (rvfi_valid && rvfi_trap && (t_cause == 5'd4));
      c_exc_6:      cover (rvfi_valid && rvfi_trap && (t_cause == 5'd6));
      c_exc_7:      cover (rvfi_valid && rvfi_trap && (t_cause == 5'd7));
      c_exc_11:     cover (rvfi_valid && rvfi_trap && (t_cause == 5'd11));
      c_wfi:        cover (rvfi_valid && !rvfi_trap && (rvfi_insn == 32'h1050_0073));
    end
  end
`endif
  (* hierconn *) wire [31:0] \dut.u_rvfi.ex_mip_q ;
  (* hierconn *) wire [31:0] \dut.u_rvfi.mem_mip_q ;
  (* hierconn *) wire [31:0] \dut.u_rvfi.wb_mip_q ;
`endif

`ifdef PROPS_LAT
`define PROPS_ZERO_WAIT
`endif
`ifdef PROPS_ZERO_WAIT
  // --- One-cycle memories, for the latency and for the search for seeded interrupt faults -----
  logic i_rsp_due, d_rsp_due;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) {i_rsp_due, d_rsp_due} <= 2'b00;
    else         {i_rsp_due, d_rsp_due} <= {imem_req_valid && imem_req_ready, dmem_req_valid && dmem_req_ready};
  end
  always @* begin
    m_ready: assume (imem_req_ready && dmem_req_ready);
    if (rst_ni) m_rsp: assume ((imem_rsp_valid == i_rsp_due) && (dmem_rsp_valid == d_rsp_due));
  end
`endif

`ifdef PROPS_LAT
  // --- Interrupt latency (section 3.4) --------------------------------------------------------
  // Assumed: ready is always 1, every response comes in the next cycle, no multiply or divide in
  // EX. Then a request that stays visible leads to an interrupt entry, in which the fetch
  // request of the handler goes out, at most 7 cycles after the first cycle it is visible in.
  always @* if (rst_ni) m_md: assume (!(e.valid && e.ctrl.md));

  (* hierconn *) wire \dut.irq_req ;
  logic [3:0] l_age;               // cycles since the request became visible, this one not counted
  logic       l_fetch_q;           // the entry was in the last cycle; its request, held or not
  logic [31:0] l_vec_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                                     l_age <= 4'd0;
    else if (!\dut.irq_req || rvfi_ext_irq_valid)    l_age <= 4'd0;
    else if (l_age != 4'd15)                         l_age <= l_age + 4'd1;
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_latency:  assert ((l_age < 4'd7) || !\dut.irq_req || rvfi_ext_irq_valid);
      // The handler's request is the one presented in the cycle of the entry: with ready always
      // 1 no earlier request can still be waiting.
      p_handler:  assert (!rvfi_ext_irq_valid || (imem_req_valid && (imem_req_addr == {rvfi_csr_mtvec_rdata[31:2], 2'b00})));
      i_out_due:  assert ((i_out <= 8'd1) && (i_rsp_due == (i_out == 8'd1)) && (d_rsp_due == (d_out == 8'd1)));
      i_no_held:  assert (!\dut.u_fetch.held_q );
    end
  end
`ifdef PROPS_COVER_LAT
  // Every latency of the table occurs, so 7 is not only a bound but the maximum.
  for (genvar i = 3; i <= 7; i++) begin : g_lat
    always @(posedge clk_i) if (rst_ni) c_lat: cover (rvfi_ext_irq_valid && (32'(l_age) == i));
  end
`endif
`endif

`ifdef PROPS_LIVE
  // --- The core does not hang -----------------------------------------------------------------
  // Assumed, as in riscv-formal's liveness check: a request waits at most two cycles for ready
  // and a response comes at most three cycles after its request, or after the response before it
  // if that is later. Then something commits, an
  // instruction or a trap entry, at least every LIVE_MAX cycles, not counting the cycles in
  // which the multiply/divide unit works. That the unit always finishes, after at most 35
  // cycles, is proven on the unit alone (formal/muldiv/muldiv_hs.sv).
  localparam int unsigned LIVE_MAX = `PROPS_LIVE_MAX;
  (* hierconn *) wire \dut.md_done ;
  (* hierconn *) wire \dut.u_fetch.held_q ;
  (* hierconn *) wire \dut.u_fetch.stale_q ;
  logic [1:0] v_iwait, v_dwait, v_iage, v_dage;
  logic [5:0] v_idle;              // cycles since the last commit, or since the unit last worked
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {v_iwait, v_dwait, v_iage, v_dage} <= '0;
      v_idle <= '0;
    end else begin
      v_iwait <= (imem_req_valid && !imem_req_ready) ? v_iwait + 2'd1 : 2'd0;
      v_dwait <= (dmem_req_valid && !dmem_req_ready) ? v_dwait + 2'd1 : 2'd0;
      v_iage  <= ((i_out != 8'd0) && !imem_rsp_valid) ? v_iage + 2'd1 : 2'd0;
      v_dage  <= ((d_out != 8'd0) && !dmem_rsp_valid) ? v_dage + 2'd1 : 2'd0;
      v_idle  <= (w.valid || (e.valid && e.ctrl.md && !\dut.md_done )) ? 6'd0 : v_idle + 6'(v_idle != 6'd63);
    end
  end
  always @* if (rst_ni) m_fair: assume ((v_iwait <= 2'd2) && (v_dwait <= 2'd2) && (v_iage <= 2'd2) && (v_dage <= 2'd2));
  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_live_held:  assert (\dut.u_fetch.held_q == (v_iwait != 2'd0));
      i_live_stale: assert (!\dut.u_fetch.stale_q || (v_iwait >= 2'd2));
      // The last request that is allowed can only have gone out while an older one was waiting.
      i_live_full:  assert ((FETCH_DEPTH == 1) || (i_out != 8'(FETCH_DEPTH)) || (v_iage != 2'd0));
      // While a request waits, no other goes out. So when all but one of the allowed ones are
      // outstanding, no response has come since it was presented.
      i_live_wait:  assert ((FETCH_DEPTH == 1) || (v_iwait == 2'd0) || (i_out != 8'(FETCH_DEPTH - 1)) || (v_iage >= v_iwait));
      // As many responses to discard as fetches are allowed: the last of these requests was accepted,
      // or had been outstanding, for a cycle before the redirect. The oldest response is due now.
      i_live_disc:  assert ((FETCH_DEPTH == 1) || (32'(f_disc) != FETCH_DEPTH) || (v_iage == 2'd2));
      p_progress:   assert (32'(v_idle) <= LIVE_MAX);
    end
  end
`ifdef PROPS_COVER_LIVE
  always @(posedge clk_i) if (rst_ni) c_progress: cover (32'(v_idle) == LIVE_MAX);
`endif
`endif

`ifdef PROPS_SEM
  // --- What the instructions compute ----------------------------------------------------------
  // riscv-formal's own check of an instruction (rvfi_insn_check, unmodified) on every record of
  // an instruction its model knows: registers, result, next PC, memory access and trap. Its
  // "insn" checks say this for one cycle at a given depth; here it is an invariant. For TINY
  // the instruction names x0 to x15 only; group trap covers the others.
  // The three instances of the model get the instruction in MEM, the one in WB, and the record.
  logic        xw_valid, xm_valid, xm_trap, xm_regs, xw_regs;
  logic [4:0]  xm_rs1, xm_rs2, xm_rd, xw_rs1, xw_rs2, xw_rd;
  logic [31:0] xm_result, xm_next, xm_addr, xm_wdata;
  logic [3:0]  xm_rmask, xm_wmask;

  `PROPS_ISA_MODEL u_xw (
    .rvfi_valid(rvfi_valid), .rvfi_insn, .rvfi_pc_rdata, .rvfi_rs1_rdata, .rvfi_rs2_rdata, .rvfi_mem_rdata,
    .spec_valid(xw_valid), .spec_trap(), .spec_rs1_addr(xw_rs1), .spec_rs2_addr(xw_rs2), .spec_rd_addr(xw_rd),
    .spec_rd_wdata(), .spec_pc_wdata(), .spec_mem_addr(), .spec_mem_rmask(), .spec_mem_wmask(), .spec_mem_wdata());
  `PROPS_ISA_MODEL u_xm (
    .rvfi_valid(m.valid), .rvfi_insn(mr.insn), .rvfi_pc_rdata({m.pc, 2'b00}),
    .rvfi_rs1_rdata(mr.rs1_val), .rvfi_rs2_rdata(mr.rs2_val), .rvfi_mem_rdata(32'd0),
    .spec_valid(xm_valid), .spec_trap(xm_trap), .spec_rs1_addr(xm_rs1), .spec_rs2_addr(xm_rs2),
    .spec_rd_addr(xm_rd), .spec_rd_wdata(xm_result), .spec_pc_wdata(xm_next), .spec_mem_addr(xm_addr),
    .spec_mem_rmask(xm_rmask), .spec_mem_wmask(xm_wmask), .spec_mem_wdata(xm_wdata));
  assign xw_regs = !RV32E || !(xw_rs1[4] || xw_rs2[4] || xw_rd[4]);
  assign xm_regs = !RV32E || !(xm_rs1[4] || xm_rs2[4] || xm_rd[4]);

  // The check is asked to look exactly when its model knows the instruction. The assumption in it
  // that the model does is therefore not needed, and scripts/props.py removes it.
  rvfi_insn_check u_check (
    .clock(clk_i), .reset(!rst_ni), .check(rvfi_valid && xw_valid && xw_regs),
    .rvfi_valid, .rvfi_order, .rvfi_insn, .rvfi_trap, .rvfi_halt, .rvfi_intr, .rvfi_mode, .rvfi_ixl,
    .rvfi_rs1_addr, .rvfi_rs2_addr, .rvfi_rs1_rdata, .rvfi_rs2_rdata, .rvfi_rd_addr, .rvfi_rd_wdata,
    .rvfi_pc_rdata, .rvfi_pc_wdata, .rvfi_mem_addr, .rvfi_mem_rmask, .rvfi_mem_wmask, .rvfi_mem_rdata,
    .rvfi_mem_wdata, .rvfi_mem_fault, .rvfi_mem_fault_rmask, .rvfi_mem_fault_wmask);

  // ID/EX holds what the decoder makes of the instruction word.
  rvp_pkg::ctrl_t    x_ctrl;
  rvp_pkg::csr_acc_t x_csr;
  logic [31:0]       x_imm;
  logic [4:0]        x_rd, x_rs1, x_rs2, x_cause;
  logic              e_word, m_word;      // an instruction, not an interrupt or a failed fetch

  rvp_decode #(.RV32E(RV32E), .EXT_M(EXT_M)) u_x_decode (
    .insn_i(er_insn), .fetch_err_i(1'b0), .ctrl_o(x_ctrl), .csr_o(x_csr), .imm_o(x_imm), .rd_o(x_rd),
    .rs1_o(x_rs1), .rs2_o(x_rs2), .cause_o(x_cause));
  assign e_word = e.valid && !e_irq && !((e.ctrl.cls == rvp_pkg::CLS_EXC) && (e.cause == rvp_pkg::CAUSE_INSN_FAULT));
  assign m_word = m.valid && !m_irq && !((m.cls == rvp_pkg::CLS_EXC) && (m.cause == rvp_pkg::CAUSE_INSN_FAULT));

  function automatic logic same_lanes(input logic [3:0] mask, input logic [31:0] a, input logic [31:0] b);
    same_lanes = (!mask[0] || (a[7:0] == b[7:0])) && (!mask[1] || (a[15:8] == b[15:8])) &&
                 (!mask[2] || (a[23:16] == b[23:16])) && (!mask[3] || (a[31:24] == b[31:24]));
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_x_decode:  assert (!e_word || ({e.ctrl, e.rd, e.rs1, e.rs2} == {x_ctrl, x_rd, x_rs1, x_rs2}));
      i_x_imm:     assert (!e_word || (e.imm == x_imm + (((x_ctrl.ct == rvp_pkg::CT_BRANCH) ||
                                                          (x_ctrl.ct == rvp_pkg::CT_JAL)) ? {e.pc, 2'b00} : 32'd0)));
      i_x_cause:   assert (!(e_word && e_fl) || (e.cause == x_cause));
      // A failed fetch shows the word 0, which no model knows.
      i_x_e_fault: assert (!(e.valid && !e_word && !e_irq) || (er_insn == 32'd0));
      i_x_m_fault: assert (!(m.valid && !m_word && !m_irq) || (mr.insn == 32'd0));
      i_x_zero:    assert (!m.valid || m_irq || (((mr.rs1 != 5'd0) || (mr.rs1_val == 32'd0)) &&
                                        ((mr.rs2 != 5'd0) || (mr.rs2_val == 32'd0))));
      // EX/MEM holds what the model says, before the memory has answered.
      if (m_word && xm_valid && xm_regs) begin
        i_x_trap:  assert (xm_trap == (m.cls == rvp_pkg::CLS_EXC));
        i_x_regs:  assert ((mr.rs1 == xm_rs1) && (mr.rs2 == xm_rs2));
        i_x_none:  assert (!xm_trap || ((mr.rmask == 4'd0) && (mr.wmask == 4'd0)));
        if (!xm_trap) begin
          i_x_cls:    assert (m.cls == ((xm_rmask != 4'd0) ? rvp_pkg::CLS_LOAD :
                                        (xm_wmask != 4'd0) ? rvp_pkg::CLS_STORE : rvp_pkg::CLS_ORDINARY));
          i_x_rd:     assert (m.rd == xm_rd);
          i_x_next:   assert ({mr.next_pc, 2'b00} == xm_next);
          i_x_lanes:  assert ((mr.rmask == xm_rmask) && (mr.wmask == xm_wmask));
          i_x_addr:   assert (((xm_rmask | xm_wmask) == 4'd0) || ({mr.addr, 2'b00} == xm_addr));
          i_x_wdata:  assert (same_lanes(xm_wmask, mr.wdata, xm_wdata));
          i_x_result: assert ((m.cls != rvp_pkg::CLS_ORDINARY) || (xm_rd == 5'd0) || (m.result == xm_result));
          i_x_load:   assert ((m.cls != rvp_pkg::CLS_LOAD) || ((m.funct3 == mr.insn[14:12]) &&
                              (m.result == mr.rs1_val + {{20{mr.insn[31]}}, mr.insn[31:20]})));
        end
      end
    end
  end

  // Each instruction of the model can reach the check without a trap; the list is generated.
`ifdef PROPS_COVER_SEM
`include "isa_covers.svh"
`endif

`ifndef RVP_FORMAL_TINY
  // A multiply or divide: the operands do not change while the unit works on them, and are the
  // ones it took. No load ahead of an instruction in EX writes a register that one reads.
  (* hierconn *) wire [2:0]  \dut.g_muldiv.u_muldiv.state_q ;
  (* hierconn *) wire [31:0] \dut.g_muldiv.u_muldiv.alt_a_q ;
  (* hierconn *) wire [31:0] \dut.g_muldiv.u_muldiv.alt_b_q ;
  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_x_md:       assert ((\dut.g_muldiv.u_muldiv.state_q == 3'd0) || (e.valid && e.ctrl.md &&
                            (\dut.g_muldiv.u_muldiv.alt_a_q == \dut.ex_rs1_val ) &&
                            (\dut.g_muldiv.u_muldiv.alt_b_q == \dut.ex_rs2_val )));
      i_x_load_use: assert (!(e.valid && m.valid && (m.cls == rvp_pkg::CLS_LOAD) && (m.rd != 5'd0) &&
                              ((e.rs1 == m.rd) || (e.rs2 == m.rd))));
    end
  end
`endif
`endif

`ifdef PROPS_GUESS
  // --- Predictions are used and learned from (docs/predictor.md sections 2 to 4) ----------------
  // A core that undoes right predictions, asks for nothing while it could, or tells the buffer something wrong still executes
  // every instruction as it should: only time is lost, and no other group sees it.
  // p_redirect: EX redirects exactly in the cases of the table in docs/predictor.md section 4. p_jumped: whether IF went on at a predicted
  // address is what the requests on the bus say, not only what the core claims. p_wr_*: the buffer hears of every
  // instruction that can still commit once, in its first cycle in EX, and hears the truth. p_request, p_follow: IF asks for the next word
  // whenever there is a place for it, at the predicted address if there is a hit that it can follow. p_target: in the cycle in which
  // the program counter is set the new address is asked for at once, if the memory still takes a request.
  (* hierconn *) wire        \dut.flush ;
  (* hierconn *) wire        \dut.id_jumped ;
  (* hierconn *) wire        \dut.btb_hit ;
  (* hierconn *) wire [31:2] \dut.btb_target ;
  (* hierconn *) wire [31:2] \dut.redirect_target ;
  (* hierconn *) wire [31:2] \dut.flush_target ;
  (* hierconn *) wire        \dut.g_btb.u_btb.wr_valid_i ;
  (* hierconn *) wire [31:2] \dut.g_btb.u_btb.wr_seq_i ;
  (* hierconn *) wire        \dut.g_btb.u_btb.wr_jumped_i ;
  (* hierconn *) wire        \dut.g_btb.u_btb.wr_right_i ;
  (* hierconn *) wire        \dut.g_btb.u_btb.wr_taken_i ;
  (* hierconn *) wire [31:2] \dut.g_btb.u_btb.wr_target_i ;

  logic g_redir;                   // the program counter is set by EX or WB
  logic g_new;                     // the instruction in EX came there at the last edge
  logic g_open;                    // a request that is kept was transferred, and none behind it
  assign g_redir = \dut.redirect || \dut.flush ;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      g_new  <= 1'b0;
      g_open <= 1'b0;
    end else begin
      g_new <= \dut.id_adv && !g_redir;
      if (imem_req_valid && imem_req_ready && !(\dut.u_fetch.held_q && (\dut.u_fetch.stale_q || g_redir))) g_open <= 1'b1;
      else if (g_redir) g_open <= 1'b0;
    end
  end

  // A bit for each instruction that was asked for and is not in EX yet, the oldest in bit 0: the word behind it was asked for at a
  // predicted address. The bit of the instruction that enters EX goes along.
  logic [2:0]    g_marks, g_marks_now;
  logic [CW-1:0] g_young;          // the number of the youngest, when a request is made behind it
  logic          g_guessed, g_mark_ex;
  assign g_young     = f_count + f_out - f_disc - CW'(1);
  assign g_guessed   = g_open && \dut.btb_hit && imem_req_valid && !\dut.u_fetch.held_q && !g_redir;
  assign g_marks_now = g_marks | (3'(g_guessed) << g_young);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      g_marks   <= '0;
      g_mark_ex <= 1'b0;
    end else begin
      g_marks   <= g_redir ? '0 : \dut.id_adv ? g_marks_now >> 1 : g_marks_now;
      g_mark_ex <= \dut.id_adv && !g_redir && g_marks_now[0];
    end
  end

  logic        g_first, g_branch, g_goes, g_there;
  logic [31:2] g_next;
  // An instruction that may commit, in its first cycle in EX, and not a carrier, FENCE.I or MRET
  assign g_first  = e.valid && g_new && !e_fl && !m_fl && !w_fl;
  assign g_goes   = \dut.ex_ct_taken && !\dut.ex_target [1];                      // a transfer to an aligned target
  assign g_branch = g_goes && (e.ctrl.ct != rvp_pkg::CT_JALR);                     // that the buffer may learn
  assign g_next   = g_goes ? \dut.ex_target [31:2] : e.pc + 30'd1;
  // IF went on where the instruction goes. For JALR that does not count, and a taken transfer to a misaligned address goes nowhere.
  assign g_there  = !g_goes ? !g_mark_ex : (g_branch && g_mark_ex && (f_head_pc == g_next));

  logic g_room, g_blocked, g_space;
  assign g_space   = \dut.u_fetch.fetch_en_q && !\dut.u_fetch.held_q && (8'(f_out) < 8'(FETCH_DEPTH));
  assign g_room    = \dut.u_fetch.fetch_en_q && !\dut.u_fetch.held_q && (8'(f_count) + 8'(f_out) < 8'(FETCH_DEPTH));
  assign g_blocked = g_open && \dut.btb_hit && \dut.u_fetch.jump_q ;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_new:         assert (!e.valid || (g_new == !\dut.redir_done_q ));
      p_open:        assert (g_open == \dut.u_fetch.follow_q );
      p_redirect:    assert (\dut.redirect == (g_first && !g_there && !(\dut.ex_ct_taken && \dut.ex_target [1])));
      i_marks:       assert (g_marks == (3'(\dut.u_fetch.jump_q ) << (f_jump_pos - 1)));
      p_jumped:      assert (!g_first || (\dut.id_jumped == g_mark_ex));
      p_straight:    assert (!g_first || g_mark_ex || (f_head_pc == e.pc + 30'd1));
      p_wr_once:     assert (\dut.g_btb.u_btb.wr_valid_i == g_first);
      p_wr_seq:      assert (!g_first || (\dut.g_btb.u_btb.wr_seq_i == e.pc + 30'd1));
      p_wr_jumped:   assert (!g_first || (\dut.g_btb.u_btb.wr_jumped_i == g_mark_ex));
      p_wr_taken:    assert (!g_first || (\dut.g_btb.u_btb.wr_taken_i == g_branch));
      p_wr_target:   assert (!(g_first && g_branch) || (\dut.g_btb.u_btb.wr_target_i == g_next));
      p_wr_right:    assert (!(g_first && g_branch) || (\dut.g_btb.u_btb.wr_right_i == g_there));
      p_request:     assert (!(g_room && !g_redir && !g_blocked) || imem_req_valid);
      p_blocked:     assert (!(g_room && !g_redir && g_blocked) || !imem_req_valid);
      p_follow:      assert (!(g_room && !g_redir && !g_blocked && g_open && \dut.btb_hit ) || (imem_req_addr[31:2] == \dut.btb_target ));
      p_target:      assert (!(g_redir && g_space) ||
                             (imem_req_valid && (imem_req_addr[31:2] == (\dut.flush ? \dut.flush_target : \dut.redirect_target ))));
      p_target_ex:   assert (!(\dut.redirect && !\dut.u_fetch.held_q ) || g_space);
    end
  end
`endif

  // --- The interesting cases can happen (separate cover run) ----------------------------------
`ifdef PROPS_COVER
  (* hierconn *) wire \dut.id_jumped ;
  logic e_ct;
  assign e_ct = e.valid && (e.ctrl.ct != rvp_pkg::CT_NONE);
  // The step at which the n-th record can first appear; the depths of the bounded checks in
  // formal/rvfi are chosen from these.
  logic [3:0] n_rec;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)         n_rec <= '0;
    else if (rvfi_valid) n_rec <= n_rec + 4'd1;
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      c_rec1: cover (rvfi_valid && (n_rec == 4'd0));
      c_rec2: cover (rvfi_valid && (n_rec == 4'd1));
      c_rec3: cover (rvfi_valid && (n_rec == 4'd2));
      c_rec4: cover (rvfi_valid && (n_rec == 4'd3));
      c_rec5: cover (rvfi_valid && (n_rec == 4'd4));
      c_rec6: cover (rvfi_valid && (n_rec == 4'd5));
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      c_commit:      cover (rvfi_valid);
      c_load:        cover (rvfi_valid && (rvfi_mem_rmask != '0));
      c_store:       cover (rvfi_valid && (rvfi_mem_wmask != '0));
      c_load_fault:  cover (rvfi_valid && (rvfi_mem_fault_rmask != '0));
      c_fetch_fault: cover (rvfi_valid && rvfi_mem_fault && (rvfi_mem_fault_rmask == '0) && (rvfi_mem_fault_wmask == '0));
      c_after_trap:  cover (rvfi_valid && rvfi_intr && !rvfi_trap);
      c_discard:     cover (32'(f_disc) == FETCH_DEPTH);
      c_stale:       cover (\dut.u_fetch.stale_q );
`ifdef RVP_FORMAL_BTB_ON
      c_jumper1:     cover (\dut.u_fetch.jump_q && (32'(f_jump_pos) == 1));
      c_jumper2:     cover (\dut.u_fetch.jump_q && (32'(f_jump_pos) == 2));
      c_right:       cover (\dut.id_jumped && e_ct && \dut.ex_ct_taken && !\dut.redirect && !m_fl && !w_fl);
      c_wrong_to:    cover (\dut.id_jumped && e_ct && \dut.ex_ct_taken && \dut.redirect );
      c_wrong_not:   cover (\dut.id_jumped && e_ct && !\dut.ex_ct_taken && \dut.redirect );
      c_wrong_kind:  cover (\dut.id_jumped && e.valid && !e_ct && \dut.redirect );
      c_held_guess:  cover (\dut.u_fetch.held_q && \dut.u_fetch.jump_q && (\dut.u_fetch.hold_addr_q == \dut.u_fetch.jump_pc_q ) &&
                            (\dut.u_fetch.jump_pc_q != \dut.u_fetch.fetch_pc_q ));
`endif
      c_full_pipe:   cover (e.valid && m.valid && w.valid && ((FETCH_DEPTH == 1) || (f_count != '0)) && (e.rs1 != 5'd0) && (e.rs1 == m.rd) &&
                            (e.rs2 != 5'd0) && (e.rs2 == w.rd) && (e.rs1 != e.rs2));
      c_overlap:     cover (dmem_req_valid && dmem_rsp_valid && m_mem);
      c_ex_stall:    cover (e.valid && dmem_req_valid && !dmem_req_ready && w.valid);
    end
  end
`endif
endmodule
