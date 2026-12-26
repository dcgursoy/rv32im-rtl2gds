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
// P5, a reset in the first cycle only, and what a group says about its symbolic memory word.
//
// Groups, chosen by macro: PROPS_RTL (the assertions in the RTL and the protocol checker),
// PROPS_REG, PROPS_PC, PROPS_INSN, PROPS_BUS, PROPS_TRAP.

`ifndef RVP_FORMAL_DEPTH
`define RVP_FORMAL_DEPTH 3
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

  rvp_core #(
    .RV32E      (RV32E),
    .EXT_M      (EXT_M),
    .RF_RESET   (RF_RESET),
    .RESET_PC   (RESET_PC),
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
    .rvfi_mem_wdata, .rvfi_mem_fault, .rvfi_mem_fault_rmask, .rvfi_mem_fault_wmask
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
  } idex_t;
  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;
    logic [4:0]      cause;
    logic [2:0]      funct3;
  } exmem_t;
  typedef struct packed {
    logic            valid;
    logic [31:2]     pc;
    rvp_pkg::class_e cls;
    logic [4:0]      rd;
    logic [31:0]     result;
    logic [4:0]      cause;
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

  // Flush-class instructions: nothing younger will commit.
  logic e_fl, m_fl, w_fl, m_mem, w_wr;
  assign e_fl  = e.valid && e.ctrl.cls[2];
  assign m_fl  = m.valid && m.cls[2];
  assign w_fl  = w.valid && w.cls[2];
  assign m_mem = m.valid && ((m.cls == rvp_pkg::CLS_LOAD) || (m.cls == rvp_pkg::CLS_STORE));
  assign w_wr  = w.valid && (w.rd != 5'd0);

  // --- Statements every group builds on -------------------------------------------------------
  always @(posedge clk_i) begin
    if (rst_ni) begin
      // The checkers count what the design counts.
      i_ichk_out:    assert (i_out == 8'(f_out));
      i_dchk_out:    assert (d_out == (m_mem ? 8'd1 : 8'd0));
      // A carrier writes no register and is not a control transfer. Until M2
      // and M3 there are no CSR instructions, no interrupts and no multiply or divide.
      i_e_carrier:   assert (!e_fl || ((e.rd == 5'd0) && (e.ctrl.ct == rvp_pkg::CT_NONE) && !e.ctrl.md));
      i_m_carrier:   assert (!m_fl || (m.rd == 5'd0));
      i_w_carrier:   assert (!w_fl || (w.rd == 5'd0));
      i_no_csr:      assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_CSR)) &&
                             !(m.valid && (m.cls == rvp_pkg::CLS_CSR)) &&
                             !(w.valid && (w.cls == rvp_pkg::CLS_CSR)));
      i_no_irq:      assert (!(e.valid && (e.ctrl.cls == rvp_pkg::CLS_IRQ)) &&
                             !(m.valid && (m.cls == rvp_pkg::CLS_IRQ)) &&
                             !(w.valid && (w.cls == rvp_pkg::CLS_IRQ)));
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
      i_f_held_addr: assert (!\dut.u_fetch.held_q || \dut.u_fetch.stale_q ||
                             (\dut.u_fetch.hold_addr_q == \dut.u_fetch.fetch_pc_q ));
      i_f_next:      assert (\dut.u_fetch.fetch_pc_q == f_head_pc + 30'(f_count) + 30'(f_out - f_disc));
      // A held request, kept or stale, was granted a place in the FIFO.
      i_f_held_room: assert (!\dut.u_fetch.held_q || (8'(f_count) + 8'(f_out) < 8'(FETCH_DEPTH)));
    end
  end
  // The outstanding requests that are not discarded are for consecutive addresses.
  for (genvar i = 0; i < FETCH_DEPTH; i++) begin : g_out
    always @(posedge clk_i) begin
      if (rst_ni) i_f_out_addr: assert (!((CW'(i) >= f_disc) && (CW'(i) < f_out)) ||
        (\dut.u_fetch.a_out_addr_q [30*i +: 30] == f_head_pc + 30'(f_count) + 30'(CW'(i) - f_disc)));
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
      i_e_op1:       assert (!(e.valid && !m_r && !w_r && r_known && (e.rs1 == r)) || (e.op1 == r_val));
      i_e_op2:       assert (!(e.valid && !m_r && !w_r && r_known && (e.rs2 == r)) || (e.op2 == r_val));
      p_ex_rs1:      assert (!(e.valid && e_known && (e.rs1 == r)) || (\dut.ex_rs1_val == e_turn));
      p_ex_rs2:      assert (!(e.valid && e_known && (e.rs2 == r)) || (\dut.ex_rs2_val == e_turn));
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
  // record is RESET_PC. This is "pc_fwd" without its bound; until M3 there are no interrupts,
  // so there is no exception to it. p_order: records are numbered without a gap.
  logic [31:0] c_next;
  logic [63:0] c_order;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      c_next  <= RESET_PC;
      c_order <= '0;
    end else if (rvfi_valid) begin
      c_next  <= rvfi_pc_wdata;
      c_order <= c_order + 64'd1;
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
      p_order:    assert (!rvfi_valid || (rvfi_order == c_order));
      i_order:    assert (\dut.u_rvfi.order_q == c_order);
      i_c_align:  assert (c_next[1:0] == 2'b00);
      i_m_pc:     assert (!(m.valid && !w_fl) || (m.pc == c_mem));
      i_e_pc:     assert (!(e.valid && !w_fl && !m_fl) || (e.pc == c_ex));
      i_id_pc:    assert (w_fl || m_fl || e_fl || (e_ct_ok && !\dut.redir_done_q ) ||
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
      if (rst_ni) i_fifo_word: assert (!((CW'(i) < f_count) && (f_head_pc + 30'(i) == a_addr)) ||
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
                        (a_err == ((e.ctrl.cls == rvp_pkg::CLS_EXC) && (e.cause == rvp_pkg::CAUSE_INSN_FAULT)))));
      i_m_word: assert (!(m.valid && (m.pc == a_addr)) || ((mr.insn == a_seen) &&
                        (a_err == ((m.cls == rvp_pkg::CLS_EXC) && (m.cause == rvp_pkg::CAUSE_INSN_FAULT)))));
      i_w_word: assert (!(w.valid && (w.pc == a_addr)) || ((wr.insn == a_seen) &&
                        (a_err == ((w.cls == rvp_pkg::CLS_EXC) && (w.cause == rvp_pkg::CAUSE_INSN_FAULT)))));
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
                           ((e.cause == rvp_pkg::CAUSE_INSN_FAULT) || (e.cause == rvp_pkg::CAUSE_ILLEGAL)));
      i_w_access:  assert (!(w.valid && !d_done_q) || ((wr.rmask == '0) && (wr.wmask == '0)));
    end
  end
`endif

`ifdef PROPS_TRAP
  // --- What may retire without a trap ---------------------------------------------------------
  // p_complete: a word that is not an instruction of this configuration never retires without
  // a trap. The list is written from section 3.1 and does not use the decoder. For TINY it
  // contains the rule on x16 to x31.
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
      default:    supported = 1'b0;
    endcase
    reads2 = (i[6:0] == 7'b0110011) || (i[6:0] == 7'b0100011) || (i[6:0] == 7'b1100011);
    reads1 = reads2 || (i[6:0] == 7'b0010011) || (i[6:0] == 7'b0000011) || (i[6:0] == 7'b1100111);
    writes = (i[6:0] != 7'b0100011) && (i[6:0] != 7'b1100011) && (i[6:0] != 7'b0001111);
    if (RV32E && ((reads2 && i[24]) || (reads1 && i[19]) || (writes && i[11]))) supported = 1'b0;
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_complete:  assert (!rvfi_valid || rvfi_trap || supported(rvfi_insn));
      p_trap_rd:   assert (!(rvfi_valid && rvfi_trap) || (rvfi_rd_addr == 5'd0));
      p_intr:      assert (!rvfi_valid || (rvfi_intr == t_last));
      i_e_support: assert (!e.valid || (supported(er_insn) ||
                           ((e.ctrl.cls == rvp_pkg::CLS_EXC) && ((e.cause == rvp_pkg::CAUSE_ILLEGAL) ||
                                                                 (e.cause == rvp_pkg::CAUSE_INSN_FAULT)))));
      i_e_illegal: assert (!(e.valid && supported(er_insn)) ||
                           !((e.ctrl.cls == rvp_pkg::CLS_EXC) && (e.cause == rvp_pkg::CAUSE_ILLEGAL)));
      i_m_support: assert (!m.valid || supported(mr.insn) || (m.cls == rvp_pkg::CLS_EXC));
      i_w_support: assert (!w.valid || supported(wr.insn) || (w.cls == rvp_pkg::CLS_EXC));
      // p_illegal: cause 2 goes with exactly the words that are not supported and were fetched
      // without an error.
      p_illegal_w: assert (!(w.valid && (w.cls == rvp_pkg::CLS_EXC) && (w.cause == rvp_pkg::CAUSE_ILLEGAL)) ||
                           !supported(wr.insn));
      i_illegal_m: assert (!(m.valid && (m.cls == rvp_pkg::CLS_EXC) && (m.cause == rvp_pkg::CAUSE_ILLEGAL)) ||
                           !supported(mr.insn));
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
      i_e_fence: assert (!(e.valid && is_fence(er_insn)) || (e.ctrl.cls == rvp_pkg::CLS_EXC) ||
                         ((e.ctrl.cls == (er_insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (e.rd == 5'd0) && (e.ctrl.ct == rvp_pkg::CT_NONE)));
      i_m_fence: assert (!(m.valid && is_fence(mr.insn)) || (m.cls == rvp_pkg::CLS_EXC) ||
                         ((m.cls == (mr.insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (m.rd == 5'd0) && (mr.next_pc == m.pc + 30'd1)));
      i_w_fence: assert (!(w.valid && is_fence(wr.insn)) || (w.cls == rvp_pkg::CLS_EXC) ||
                         ((w.cls == (wr.insn[12] ? rvp_pkg::CLS_FENCEI : rvp_pkg::CLS_ORDINARY)) &&
                          (w.rd == 5'd0) && (wr.next_pc == w.pc + 30'd1)));
    end
  end

  logic t_last;                    // the last record was a trap
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)         t_last <= 1'b0;
    else if (rvfi_valid) t_last <= rvfi_trap;
  end
  (* hierconn *) wire \dut.u_rvfi.intr_q ;
  always @(posedge clk_i) if (rst_ni) i_intr: assert (\dut.u_rvfi.intr_q == t_last);
`endif

  // --- The interesting cases can happen (separate cover run) ----------------------------------
`ifdef PROPS_COVER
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
      c_full_pipe:   cover (e.valid && m.valid && w.valid && ((FETCH_DEPTH == 1) || (f_count != '0)) && (e.rs1 != 5'd0) && (e.rs1 == m.rd) &&
                            (e.rs2 != 5'd0) && (e.rs2 == w.rd) && (e.rs1 != e.rs2));
      c_overlap:     cover (dmem_req_valid && dmem_rsp_valid && m_mem);
      c_ex_stall:    cover (e.valid && dmem_req_valid && !dmem_req_ready && w.valid);
    end
  end
`endif
endmodule
