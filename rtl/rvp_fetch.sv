// rvp_fetch: the IF stage (docs/spec.md section 5.3).
//
// Issues fetch requests, buffers the responses in a FIFO of FETCH_DEPTH entries and tracks the
// PC of the entry at the head. The head is the IF/ID pipeline register: ID decodes it in place
// and pops it when the instruction moves on to EX.
//
// Two properties shape the code:
//   - The request outputs are functions of registers and of the two redirect inputs only.
//     They never look at an instruction-interface input or at id_pop_i (sections 4.6, 5.3).
//   - A request that has been presented is never changed or withdrawn (rule P2). A redirect
//     that finds a request still waiting for imem_req_ready_i lets it finish and discards its
//     response.
//
// With PREDICT = 1 the next request may go to an address that a branch target buffer names
// (docs/predictor.md section 3). IF only follows the hint; EX finds out whether it was right.
//
// PCs are kept as word addresses, bits 31:2.

module rvp_fetch #(
  parameter int unsigned FETCH_DEPTH = 3,
  parameter int unsigned PREDICT     = 0,
  parameter logic [31:0] RESET_PC    = 32'h8000_0000
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // instruction interface (section 4.3)
  output logic        imem_req_valid_o,
  input  logic        imem_req_ready_i,
  output logic [31:0] imem_req_addr_o,
  input  logic        imem_rsp_valid_i,
  input  logic [31:0] imem_rsp_rdata_i,
  input  logic        imem_rsp_err_i,

  // redirects: a taken control transfer in EX, a commit flush in WB (WB has priority)
  input  logic        ex_redirect_i,
  input  logic [31:2] ex_target_i,
  input  logic        wb_flush_i,
  input  logic [31:2] wb_target_i,

  // the branch target buffer, read with the address behind the last request
  output logic [31:2] btb_seq_o,
  input  logic        btb_hit_i,
  input  logic [31:2] btb_target_i,

  // the FIFO head, to ID
  output logic        id_valid_o,
  output logic [31:2] id_pc_o,
  output logic [31:0] id_insn_o,      // 0 when the fetch failed
  output logic        id_err_o,
  input  logic        id_pop_i,       // the head leaves ID at this clock edge
  output logic        jumped_o        // the instruction that left ID at the last edge was followed
                                      // by a predicted address, which is id_pc_o now
);

  if (FETCH_DEPTH < 1 || FETCH_DEPTH > 3) begin : g_bad_depth
    $error("rvp_fetch: FETCH_DEPTH must be 1, 2 or 3");
  end
  if (RESET_PC[1:0] != 2'b00) begin : g_bad_reset_pc
    $error("rvp_fetch: RESET_PC must have bits 1:0 zero");
  end
  if (PREDICT > 1 || (PREDICT == 1 && FETCH_DEPTH != 3)) begin : g_bad_predict
    $error("rvp_fetch: PREDICT must be 0 or 1, and 1 needs a FETCH_DEPTH of 3");
  end

  // Counters run from 0 to FETCH_DEPTH inclusive.
  localparam int unsigned CW = $clog2(FETCH_DEPTH + 1);
  localparam int unsigned SW = CW + 1;                      // width of a sum of two counters

  // --- State ----------------------------------------------------------------------------------
  logic          fetch_en_q;                   // 0 during cycle 0, then 1 (section 3.5)
  logic [31:2]   fetch_pc_q;                   // address of the next request that will be kept
  logic [31:2]   head_pc_q;                    // PC of the entry at the FIFO head

  // FIFO entries, entry 0 at the head. The words are one flat vector (entry i in bits
  // 32*i+31 : 32*i), which every tool maps to plain flops.
  logic [32*FETCH_DEPTH-1:0] word_q;
  logic [FETCH_DEPTH-1:0]    err_q;
  logic [CW-1:0] count_q;                      // entries in use

  logic [CW-1:0] out_q;                        // requests transferred and not yet answered
  logic [CW-1:0] disc_q;                       // how many of those, the oldest, are dropped

  logic          held_q;                       // a request was presented and not transferred
  logic          stale_q;                      // the held request predates a redirect
  logic [31:2]   hold_addr_q;                  // its address

  // Prediction. Constants with PREDICT = 0.
  logic          follow_q;                     // fetch_pc_q is the address behind the last kept
                                               // request, and its successor is not chosen yet
  logic          jump_q;                       // a kept instruction, the jumper, is followed by
  logic [31:2]   jump_pc_q;                    //   this predicted address
  logic          jump_head_q;                  // the jumper is the next to leave ID; if not, it is
                                               //   the one after that
  logic          jumped_q;                     // the jumper left ID at the last clock edge

  // --- Redirect -------------------------------------------------------------------------------
  logic        redirect;
  logic [31:2] target;

  assign redirect = wb_flush_i || ex_redirect_i;
  assign target   = wb_flush_i ? wb_target_i : ex_target_i;

  // --- Request --------------------------------------------------------------------------------
  // A new request needs a place for its response: entries in use plus everything outstanding
  // must be below FETCH_DEPTH. A redirect empties the FIFO in this cycle, so only the
  // outstanding requests count then (redirect rule 3); the registered count is used, a
  // response arriving in this cycle does not lower it.
  //
  // A hit of the target buffer sends the request to the predicted address. There is one register for
  // such an address, so while an earlier jumper has not left ID, a hit makes the request wait.
  logic room, out_room, new_req, hit, predict;

  assign btb_seq_o = fetch_pc_q;
  assign hit       = follow_q && btb_hit_i;

  assign room     = (SW'(count_q) + SW'(out_q)) < SW'(FETCH_DEPTH);
  assign out_room = out_q < CW'(FETCH_DEPTH);
  assign new_req  = fetch_en_q && (redirect ? out_room : (room && !(hit && jump_q)));
  assign predict  = new_req && hit && !held_q && !redirect;

  assign imem_req_valid_o = held_q || new_req;

  // The EX redirect is the late input (it follows the branch comparison), so it selects in
  // the last mux; everything else is settled from registers and the commit stage before it.
  logic        sel_ex_target;
  logic [31:2] addr_early, req_addr, req_addr_inc;

  assign sel_ex_target = ex_redirect_i && !held_q && !wb_flush_i;
  assign addr_early    = held_q     ? hold_addr_q :
                         wb_flush_i ? wb_target_i :
                         hit        ? btb_target_i : fetch_pc_q;
  assign req_addr      = sel_ex_target ? ex_target_i : addr_early;
  assign req_addr_inc  = req_addr + 30'd1;

  assign imem_req_addr_o = {req_addr, 2'b00};

  // A held request that predates a redirect, or meets one in this cycle, completes but its
  // response is discarded (redirect rule 4). Every other transferred request is kept.
  logic xfer, xfer_disc, xfer_kept;

  assign xfer      = imem_req_valid_o && imem_req_ready_i;
  assign xfer_disc = xfer && held_q && (stale_q || redirect);
  assign xfer_kept = xfer && !xfer_disc;

  // --- Response -------------------------------------------------------------------------------
  // A response with nothing outstanding is ignored. One that belongs to a discarded request,
  // or that arrives in a redirect cycle (redirect rule 2), is dropped.
  logic        rsp_take, push;
  logic [31:0] push_word;

  assign rsp_take  = imem_rsp_valid_i && (out_q != '0);
  assign push      = rsp_take && (disc_q == '0) && !redirect;
  // The data of a failed fetch is not used (rule P7); the entry holds 0 instead.
  assign push_word = imem_rsp_err_i ? 32'd0 : imem_rsp_rdata_i;

  // --- Next state -----------------------------------------------------------------------------
  // The jumper is the youngest kept instruction at the moment of the prediction. A request needs a free
  // place, so there is at most one other before it. It can leave ID in that same cycle.
  logic          jump_now, jump_head, jump_leaves;
  logic [31:2]   jump_pc;

  assign jump_now    = jump_q || predict;
  assign jump_head   = jump_q ? jump_head_q : ((count_q + out_q - disc_q) == CW'(1));
  assign jump_pc     = jump_q ? jump_pc_q   : btb_target_i;
  assign jump_leaves = jump_now && jump_head && id_pop_i;

  logic [CW-1:0] out_d, disc_d, count_d, push_idx;
  logic [31:2]   fetch_pc_d, head_pc_d;

  always_comb begin
    out_d = out_q + CW'(xfer) - CW'(rsp_take);

    // After a redirect everything that was outstanding before this cycle and is still
    // unanswered is discarded; a new request for the target, if transferred, is kept.
    if (redirect) begin
      disc_d = out_q - CW'(rsp_take) + CW'(xfer_disc);
    end else begin
      disc_d = disc_q - CW'(rsp_take && (disc_q != '0)) + CW'(xfer_disc);
    end

    // fetch_pc follows the kept requests. In a redirect cycle a kept transfer is the request
    // for the target itself, so req_addr_inc is target + 4.
    fetch_pc_d = fetch_pc_q;
    if (xfer_kept) begin
      fetch_pc_d = req_addr_inc;
    end else if (redirect) begin
      fetch_pc_d = target;
    end

    head_pc_d = head_pc_q;
    if (redirect) begin
      head_pc_d = target;
    end else if (jump_leaves) begin
      head_pc_d = jump_pc;
    end else if (id_pop_i) begin
      head_pc_d = head_pc_q + 30'd1;
    end

    if (redirect) begin
      count_d = '0;
    end else begin
      count_d = count_q + CW'(push) - CW'(id_pop_i);
    end
  end

  // The entry a response is written to: the first free one after this cycle's pop.
  assign push_idx = count_q - CW'(id_pop_i);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fetch_en_q  <= 1'b0;
      fetch_pc_q  <= RESET_PC[31:2];
      head_pc_q   <= RESET_PC[31:2];
      count_q     <= '0;
      out_q       <= '0;
      disc_q      <= '0;
      held_q      <= 1'b0;
      stale_q     <= 1'b0;
      hold_addr_q <= '0;
    end else begin
      fetch_en_q <= 1'b1;
      fetch_pc_q <= fetch_pc_d;
      head_pc_q  <= head_pc_d;
      count_q    <= count_d;
      out_q      <= out_d;
      disc_q     <= disc_d;

      // Hold register. A request for the target that is itself left waiting is not stale; a
      // later redirect makes it so (redirect rule 5).
      held_q  <= imem_req_valid_o && !imem_req_ready_i;
      stale_q <= imem_req_valid_o && !imem_req_ready_i && held_q && (stale_q || redirect);
      if (!held_q) hold_addr_q <= req_addr;
    end
  end

  if (PREDICT == 1) begin : g_predict
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        follow_q    <= 1'b0;
        jump_q      <= 1'b0;
        jump_head_q <= 1'b0;
        jump_pc_q   <= '0;
        jumped_q    <= 1'b0;
      end else begin
        follow_q    <= xfer_kept || (follow_q && !redirect);
        jump_q      <= jump_now && !jump_leaves && !redirect;
        jump_head_q <= jump_head || id_pop_i;
        jump_pc_q   <= jump_pc;
        jumped_q    <= jump_leaves;
      end
    end
  end else begin : g_no_predict
    assign follow_q    = 1'b0;
    assign jump_q      = 1'b0;
    assign jump_head_q = 1'b0;
    assign jump_pc_q   = '0;
    assign jumped_q    = 1'b0;
  end

  // FIFO storage: a shift register, so that the head needs no read mux in front of the
  // decoder. A redirect only clears the count; the entries need not change.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      word_q <= '0;
      err_q  <= '0;
    end else begin
      if (id_pop_i) begin
        for (int i = 1; i < FETCH_DEPTH; i++) begin
          word_q[32*(i-1) +: 32] <= word_q[32*i +: 32];
          err_q[i-1]             <= err_q[i];
        end
      end
      // Written after the shift so that a push into the entry being shifted wins.
      if (push) begin
        for (int i = 0; i < FETCH_DEPTH; i++) begin
          if (push_idx == CW'(i)) begin
            word_q[32*i +: 32] <= push_word;
            err_q[i]           <= imem_rsp_err_i;
          end
        end
      end
    end
  end

  // --- To ID ----------------------------------------------------------------------------------
  assign id_valid_o = (count_q != '0);
  assign id_pc_o    = head_pc_q;
  assign id_insn_o  = word_q[31:0];
  assign id_err_o   = err_q[0];
  assign jumped_o   = jumped_q;

`ifdef RVP_ASSERT
  // Shadow state for the checks; none of it feeds the design.
  logic        a_prev_wait_q;                  // a request was left waiting in the last cycle
  logic [31:2] a_prev_addr_q;
  logic        a_after_redirect_q;             // no instruction delivered since a redirect
  logic [31:2] a_target_q;
  logic [30*FETCH_DEPTH-1:0] a_out_addr_q;     // addresses of the outstanding requests
  logic [CW-1:0] a_out_idx;
  logic [31:2]   a_push_pc;                    // the PC with which the entry pushed now is decoded
  logic [CW-1:0] a_jump_pos;                   // the place of the jumper, the head is 1

  assign a_out_idx = out_q - CW'(rsp_take);
  assign a_jump_pos = jump_head_q ? CW'(1) : CW'(2);
  assign a_push_pc = (jump_q && (count_q >= a_jump_pos)) ? (jump_pc_q + 30'(count_q - a_jump_pos))
                                                         : (head_pc_q + 30'(count_q));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      a_prev_wait_q      <= 1'b0;
      a_prev_addr_q      <= '0;
      a_after_redirect_q <= 1'b0;
      a_target_q         <= '0;
      a_out_addr_q       <= '0;
    end else begin
      a_prev_wait_q <= imem_req_valid_o && !imem_req_ready_i;
      a_prev_addr_q <= req_addr;
      if (redirect) begin
        a_after_redirect_q <= 1'b1;
        a_target_q         <= target;
      end else if (id_pop_i) begin
        a_after_redirect_q <= 1'b0;
      end
      if (rsp_take) begin
        for (int i = 1; i < FETCH_DEPTH; i++) begin
          a_out_addr_q[30*(i-1) +: 30] <= a_out_addr_q[30*i +: 30];
        end
      end
      if (xfer) begin
        for (int i = 0; i < FETCH_DEPTH; i++) begin
          if (a_out_idx == CW'(i)) a_out_addr_q[30*i +: 30] <= req_addr;
        end
      end
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // The FIFO never overflows and never underflows.
      a_fifo_no_overflow: assert (!push || (push_idx < CW'(FETCH_DEPTH)));
      a_fifo_room:        assert ((SW'(count_q) + SW'(out_q)) <= SW'(FETCH_DEPTH));
      a_pop_valid:        assert (!id_pop_i || id_valid_o);
      // Section 4.3: at most FETCH_DEPTH requests outstanding, discarded ones included. With a
      // depth of 1 or 3 the counter cannot hold more; there it is a_xfer_room that looks at a
      // transfer which would make it wrap.
      a_outstanding:      assert (SW'(out_q) <= SW'(FETCH_DEPTH));
      a_xfer_room:        assert (!xfer || (a_out_idx < CW'(FETCH_DEPTH)));
      a_discard:          assert (disc_q <= out_q);
      // Rule P2 and section 3.5.
      a_req_stable:       assert (!a_prev_wait_q ||
                                  (imem_req_valid_o && (req_addr == a_prev_addr_q)));
      a_req_enable:       assert (fetch_en_q || !imem_req_valid_o);
      a_stale_held:       assert (!stale_q || held_q);
      // The guarantee of section 5.3: a word that enters the FIFO was fetched from the PC it
      // will be decoded with, and the first instruction after a redirect has the target PC.
      a_push_addr:        assert (!push || (a_out_addr_q[29:0] == a_push_pc));
      a_redirect_pc:      assert (!(a_after_redirect_q && id_valid_o) ||
                                  (id_pc_o == a_target_q));
      // The jumper is still here when its successor is chosen, and is counted right.
      a_follow_kept:      assert (!follow_q || held_q || ((count_q + out_q) != disc_q));
      a_jump_kept:        assert (!jump_q || (a_jump_pos <= (count_q + out_q - disc_q)));
      a_jump_near:        assert (!predict || ((count_q + out_q - disc_q) <= CW'(2)));
    end
  end
`endif

endmodule
