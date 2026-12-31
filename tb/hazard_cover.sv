// hazard_cover: one cover point per row of the hazard table (docs/spec.md section 5.10).
//
// Bound into rvp_core by tb/hazard_bind.sv, which only Verilator reads. Each row is written
// from the situation column of the table, in terms of what the stages hold, and not in terms
// of the resolution, so that a missing resolution does not hide the row. The testbench reads
// rows_hit at the end of a directed test (tb_top.sv, +rows).
//
// H24 is two situations; the abort of an operation by a commit flush is counted as row 27,
// and a commit flush that follows a redirect by more than one cycle (part of H25) as row 28.
// Row 18 is the first cycle of a request that follows a CSR instruction or MRET in WB.

module hazard_cover (
  input logic            clk_i,
  input logic            rst_ni,

  input logic            id_valid,
  input logic [4:0]      id_rs1,
  input logic [4:0]      id_rs2,
  input logic            id_adv,

  input logic            ex_valid,
  input rvp_pkg::class_e ex_cls,
  input logic [4:0]      ex_rd,
  input logic [4:0]      ex_rs1,
  input logic [4:0]      ex_rs2,
  input logic            ex_adv,
  input logic            ex_taken,        // a control transfer that is taken
  input logic            ex_misaligned,
  input logic            ex_md,           // a multiply or divide
  input logic            ex_md_done,      // in its last cycle, or past it

  input logic            mem_valid,
  input rvp_pkg::class_e mem_cls,
  input logic [4:0]      mem_rd,
  input logic            mem_wait,

  input logic            wb_valid,
  input rvp_pkg::class_e wb_cls,
  input logic [4:0]      wb_rd,

  input logic            redirect,
  input logic            flush,
  input logic            irq_req,

  input logic            dreq_valid,
  input logic            dreq_ready,
  input logic            dreq_we,
  input logic [31:2]     dreq_word,
  input logic            drsp_valid,
  input logic            drsp_err,
  input logic            irsp_valid,
  input logic [31:0]     id_insn,         // instruction words, from the RVFI observer behind ID
  input logic [31:0]     ex_insn,
  input logic [31:0]     mem_insn,
  input logic [31:0]     wb_insn,
  input logic            ireq_held,       // the request on the bus was already waiting
  input logic [1:0]      fetch_out        // fetch requests outstanding
);

  logic [31:0] rows_hit;
  logic [31:0] now;

  function automatic logic is_flush(input rvp_pkg::class_e c);
    is_flush = (c == rvp_pkg::CLS_EXC) || (c == rvp_pkg::CLS_FENCEI) ||
               (c == rvp_pkg::CLS_MRET) || (c == rvp_pkg::CLS_IRQ);
  endfunction
  function automatic logic is_mem(input rvp_pkg::class_e c);
    is_mem = (c == rvp_pkg::CLS_LOAD) || (c == rvp_pkg::CLS_STORE);
  endfunction

  // A register that EX reads and a stage ahead writes, counted in the cycle EX lets go of the
  // instruction, which is when the forwarded value is used.
  logic ex_uses_mem, ex_uses_wb, ex_uses_both;
  assign ex_uses_mem = ex_valid && mem_valid && (mem_rd != 0) &&
                       ((mem_rd == ex_rs1) || (mem_rd == ex_rs2));
  assign ex_uses_wb  = ex_valid && wb_valid && (wb_rd != 0) &&
                       ((wb_rd == ex_rs1) || (wb_rd == ex_rs2));
  assign ex_uses_both = ex_uses_mem && ex_uses_wb && (mem_rd == wb_rd);

  // x0 named as a source, or as the destination of an instruction that has one.
  function automatic logic reads_x0(input logic [31:0] i);
    case (i[6:2])
      5'b01100, 5'b11000, 5'b01000: reads_x0 = (i[19:15] == 0) || (i[24:20] == 0);
      5'b00100, 5'b00000, 5'b11001: reads_x0 = (i[19:15] == 0);
      default:                      reads_x0 = 1'b0;
    endcase
  endfunction
  function automatic logic writes_x0(input logic [31:0] i);
    writes_x0 = (i[11:7] == 0) && (i[6:2] != 5'b11000) && (i[6:2] != 5'b01000) && (i[6:2] != 5'b00011);
  endfunction
  logic ex_reads_x0, id_reads_x0, mem_x0, wb_x0;
  assign id_reads_x0 = reads_x0(id_insn);
  assign ex_reads_x0 = reads_x0(ex_insn);
  assign mem_x0      = writes_x0(mem_insn) && !is_flush(mem_cls);
  assign wb_x0       = writes_x0(wb_insn) && !is_flush(wb_cls);

  // Remembered for the instruction that sits in EX
  logic ex_fwd_seen_q;      // an earlier cycle in EX had a producer in MEM or WB
  logic ex_md_busy_q;       // the multiply or divide in EX was there in the last cycle too
  logic redir_prev_q;
  logic wb_enabler_q;       // a CSR instruction or MRET was in WB in the last cycle
  logic irq_req_q;
  logic redir_early_q;      // the transfer in EX redirected while the access ahead was waiting
  logic late_flush_q;       // that access got its response in the last cycle
  logic last_store_q;       // the last transferred data access was a store to this word
  logic [31:2] last_word_q;

  // The CSR instruction in EX, MEM or WB; the hold allows only one.
  logic       csr_busy;
  logic [4:0] csr_rd;
  always_comb begin
    csr_busy = 1'b1;
    csr_rd   = 5'd0;
    if (ex_valid && (ex_cls == rvp_pkg::CLS_CSR))        csr_rd = ex_rd;
    else if (mem_valid && (mem_cls == rvp_pkg::CLS_CSR)) csr_rd = mem_rd;
    else if (wb_valid && (wb_cls == rvp_pkg::CLS_CSR))   csr_rd = wb_rd;
    else                                                 csr_busy = 1'b0;
  end

  always_comb begin
    now = 32'd0;
    now[1]  = ex_uses_mem && ex_adv && (mem_cls != rvp_pkg::CLS_LOAD);
    now[2]  = ex_uses_wb && ex_adv;
    now[3]  = ex_uses_both && ex_adv;
    now[4]  = id_adv && wb_valid && (wb_rd != 0) && ((wb_rd == id_rs1) || (wb_rd == id_rs2));
    now[5]  = id_valid && ex_valid && (ex_cls == rvp_pkg::CLS_LOAD) && (ex_rd != 0) &&
              ((ex_rd == id_rs1) || (ex_rd == id_rs2)) && !redirect && !flush;
    // H6: it leaves EX now, and a producer seen earlier has gone, so only the capture has it.
    now[6]  = ex_valid && ex_adv && ex_fwd_seen_q && !ex_uses_mem && !ex_uses_wb;
    now[7]  = redirect && ex_taken;     // not a wrong prediction that is undone; those are in predict_cover.sv
    now[8]  = ex_valid && ex_md && !ex_md_done;
    now[9]  = dreq_valid && !dreq_ready;
    now[10] = mem_wait;
    now[11] = ex_valid && is_mem(ex_cls) && !ex_misaligned && mem_valid && is_mem(mem_cls) &&
              dreq_valid && drsp_valid;
    now[12] = ex_valid && is_mem(ex_cls) && !ex_misaligned &&
              ((mem_valid && is_flush(mem_cls)) || (wb_valid && is_flush(wb_cls)) ||
               (mem_valid && is_mem(mem_cls) && drsp_valid && drsp_err));
    now[13] = id_valid && csr_busy;
    now[17] = id_valid && csr_busy && (csr_rd != 0) && ((csr_rd == id_rs1) || (csr_rd == id_rs2));
    now[16] = wb_valid && (wb_cls == rvp_pkg::CLS_IRQ);
    now[18] = irq_req && !irq_req_q && wb_enabler_q;
    now[14] = wb_valid && ((wb_cls == rvp_pkg::CLS_FENCEI) || (wb_cls == rvp_pkg::CLS_MRET));
    now[15] = wb_valid && (wb_cls == rvp_pkg::CLS_EXC);
    now[19] = dreq_valid && dreq_ready && !dreq_we && last_store_q && (dreq_word == last_word_q);
    now[20] = (ex_valid && ex_adv && ex_reads_x0 && ((mem_valid && mem_x0) || (wb_valid && wb_x0))) ||
              (id_adv && id_reads_x0 && wb_valid && wb_x0);
    now[21] = ex_valid && ex_taken &&
              ((mem_valid && is_flush(mem_cls)) || (wb_valid && is_flush(wb_cls)));
    now[22] = redirect && mem_wait;
    now[23] = mem_wait && (mem_cls == rvp_pkg::CLS_LOAD) && (mem_rd != 0) && id_valid &&
              ((mem_rd == id_rs1) || (mem_rd == id_rs2));
    now[24] = ex_valid && ex_md && ex_md_done && mem_wait;
    now[27] = ex_valid && ex_md && ex_md_busy_q && flush;
    now[28] = flush && late_flush_q;
    now[25] = ((redirect || flush) && ((fetch_out != 0) || irsp_valid)) || (flush && redir_prev_q);
    now[26] = (redirect || flush) && ireq_held;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rows_hit       <= 32'd0;
      ex_fwd_seen_q  <= 1'b0;
      ex_md_busy_q   <= 1'b0;
      redir_prev_q   <= 1'b0;
      wb_enabler_q   <= 1'b0;
      irq_req_q      <= 1'b0;
      redir_early_q  <= 1'b0;
      late_flush_q   <= 1'b0;
      last_store_q   <= 1'b0;
      last_word_q    <= '0;
    end else begin
      rows_hit <= rows_hit | now;
      if (ex_adv || flush || !ex_valid) ex_fwd_seen_q <= 1'b0;
      else if (ex_uses_mem || ex_uses_wb) ex_fwd_seen_q <= 1'b1;
      ex_md_busy_q <= ex_valid && ex_md && !ex_adv && !flush;
      redir_prev_q <= redirect;
      wb_enabler_q <= wb_valid && ((wb_cls == rvp_pkg::CLS_CSR) || (wb_cls == rvp_pkg::CLS_MRET));
      irq_req_q    <= irq_req;
      redir_early_q <= mem_wait && (redirect || redir_early_q);
      late_flush_q  <= !mem_wait && redir_early_q;
      if (dreq_valid && dreq_ready) begin
        last_store_q <= dreq_we;
        last_word_q  <= dreq_word;
      end
    end
  end

  for (genvar r = 1; r <= 28; r++) begin : g_row
    c_row: cover property (@(posedge clk_i) disable iff (!rst_ni) now[r]);
  end
endmodule
