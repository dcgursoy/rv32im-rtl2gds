// predict_cover: functional coverage bins of the branch predictor (docs/predictor.md). Bound into rvp_core and
// rvp_btb like tb/func_cover.sv, and only in the coverage build. A bin is counted in tb/func_cover.cc; the names
// that have to appear are in scripts/coverage.py. Without a target buffer nothing is counted.

module predict_cover #(
  parameter int unsigned ON = 0
) (
  input logic            clk_i,
  input logic            rst_ni,

  // EX, in the first cycle of an instruction there
  input logic            ex_valid, ex_first_cycle, older_flush, ex_taken, ex_misaligned_target,
  input rvp_pkg::class_e ex_cls,
  input rvp_pkg::ct_e    ex_ct,
  input logic [2:0]      ex_funct3,
  input logic            jumped,            // IF went on at a predicted address behind it
  input logic            jumped_right,      // and this is where the instruction goes if it is taken
  input logic            redirect, wb_flush,
  input logic            id_leaves, irq_req,     // the instruction in ID goes to EX; as the carrier of an interrupt

  // IF
  input logic            predict,           // a request goes to a predicted address
  input logic            hit, held, jump_q, pop, req_valid, req_ready, room,
  input logic            jumper_at_head, jump_leaves,
  input logic            follow, table_hit,
  input logic            jumped_q, id_valid, id_err
);
  import "DPI-C" function void fcov_hit(input string name);

  function automatic string insn_name(rvp_pkg::ct_e ct, logic [2:0] f3);
    if (ct == rvp_pkg::CT_JAL) return "jal";
    if (ct == rvp_pkg::CT_JALR) return "jalr";
    case (f3)
      3'd0:    return "beq";
      3'd1:    return "bne";
      3'd4:    return "blt";
      3'd5:    return "bge";
      3'd6:    return "bltu";
      default: return "bgeu";
    endcase
  endfunction

  function automatic string class_name(rvp_pkg::class_e cls);
    case (cls)
      rvp_pkg::CLS_ORDINARY: return "ordinary";
      rvp_pkg::CLS_LOAD:   return "load";
      rvp_pkg::CLS_STORE:  return "store";
      rvp_pkg::CLS_CSR:    return "csr";
      rvp_pkg::CLS_FENCEI: return "fence_i";
      rvp_pkg::CLS_MRET:   return "mret";
      rvp_pkg::CLS_IRQ:    return "interrupt";
      default:             return "exception";
    endcase
  endfunction

  logic undone_q = 1'b0;                     // a wrong prediction was undone and nothing has left ID since
  logic fresh_q  = 1'b0;                     // in the last cycle

  if (ON != 0) begin : g_on
    always @(posedge clk_i) begin
      if (rst_ni) begin
        // What the instruction does against what IF did behind it.
        if (ex_valid && ex_first_cycle && !older_flush) begin
          if (ex_ct == rvp_pkg::CT_NONE) begin
            if (jumped) fcov_hit({"predict/not_a_transfer/", class_name(ex_cls)});
          end else if (ex_taken && ex_misaligned_target) begin
            if (jumped) fcov_hit("predict/misaligned_target/jumped");
          end else begin
            fcov_hit({"predict/", insn_name(ex_ct, ex_funct3), ex_taken ? "/taken/" : "/not_taken/", jumped ? "jumped" : "went_on"});
            if (jumped && ex_taken) fcov_hit({"predict/", (ex_ct == rvp_pkg::CT_BRANCH) ? "branch" : insn_name(ex_ct, ex_funct3),
                                              jumped_right ? "/right_place" : "/wrong_place"});
          end
        end
        // Predictions next to a flush, and next to an interrupt, whose return address is the one behind the prediction.
        if (ex_valid && ex_first_cycle && older_flush && jumped) fcov_hit("predict/jumped/behind_a_flush");
        if (undone_q && fresh_q && wb_flush) fcov_hit("predict/undone/flush_next");
        if (undone_q && id_leaves && irq_req) fcov_hit("predict/undone/then_interrupt");
        if (ex_valid && ex_first_cycle && jumped && !redirect && !older_flush && id_leaves && irq_req) fcov_hit("predict/right/then_interrupt");
        undone_q <= (redirect && jumped) || (undone_q && !id_leaves && !redirect && !wb_flush);
        fresh_q  <= redirect;

        // IF
        if (predict) begin
          fcov_hit(jumper_at_head ? "follow/jumper_is_oldest" : "follow/jumper_is_second");
          if (jump_leaves) fcov_hit("follow/jumper_leaves_at_once");
          if (!req_ready) fcov_hit("follow/target_waits");
        end
        if (hit && held) fcov_hit("follow/hit_while_held");
        if (hit && !held && !room) fcov_hit("follow/hit_without_room");
        if (hit && jump_q && room) fcov_hit("follow/hit_behind_a_jumper");
        if (hit && (redirect || wb_flush)) fcov_hit("follow/hit_in_a_redirect");
        if (jump_q && (redirect || wb_flush)) fcov_hit("follow/jumper_dropped");
        if (table_hit && !follow) fcov_hit("follow/hit_not_to_follow");
        if (jumped_q && id_valid) fcov_hit(id_err ? "follow/target_failed" : "follow/target_ready");
        if (jumped_q && !id_valid) fcov_hit("follow/target_not_there");
      end
    end
  end

  logic unused;
  assign unused = &{1'b0, req_valid, pop};
endmodule

module table_cover (
  input logic clk_i, rst_ni,
  input logic wr_valid, wr_jumped, wr_right, wr_taken, near, valid, is_strong, same_tag
);
  import "DPI-C" function void fcov_hit(input string name);

  always @(posedge clk_i) begin
    if (rst_ni && wr_valid) begin
      if (wr_taken && wr_right) begin
        fcov_hit(!valid ? "table/right/gone" : !same_tag ? "table/right/replaced" : is_strong ? "table/right/strong" : "table/right/weak");
      end else if (wr_taken && !near) begin
        fcov_hit(wr_jumped ? "table/far/jumped" : "table/far/went_on");
      end else if (wr_taken) begin
        fcov_hit({"table/enter/", !valid ? "empty" : same_tag ? "own" : "other", !valid ? "" : is_strong ? "_strong" : "_weak"});
      end else if (wr_jumped) begin
        fcov_hit(!valid ? "table/drop/gone" : is_strong ? "table/drop/strong" : "table/drop/weak");
      end
    end
  end
endmodule

bind rvp_core predict_cover #(
  .ON(BTB_ENTRIES)
) u_predict_cover (
  .clk_i, .rst_ni,
  .ex_valid            (idex_q.valid),
  .ex_first_cycle      (!redir_done_q),
  .older_flush         (older_flush),
  .ex_taken            (ex_ct_taken),
  .ex_misaligned_target(ex_target[1]),
  .ex_cls              (idex_q.ctrl.cls),
  .ex_ct               (idex_q.ctrl.ct),
  .ex_funct3           (u_rvfi.ex_insn_q[14:12]),
  .jumped              (id_jumped),
  .jumped_right        (id_pc == ex_target[31:2]),
  .redirect            (redirect),
  .wb_flush            (flush),
  .id_leaves           (id_adv && !redirect && !flush),
  .irq_req             (irq_req),
  .predict             (u_fetch.predict),
  .hit                 (u_fetch.hit),
  .held                (u_fetch.held_q),
  .jump_q              (u_fetch.jump_q),
  .pop                 (u_fetch.id_pop_i),
  .req_valid           (imem_req_valid_o),
  .req_ready           (imem_req_ready_i),
  .room                (u_fetch.room),
  .jumper_at_head      (u_fetch.jump_head),
  .jump_leaves         (u_fetch.jump_leaves),
  .follow              (u_fetch.follow_q),
  .table_hit           (btb_hit),
  .jumped_q            (id_jumped),
  .id_valid            (id_valid),
  .id_err              (id_err)
);

bind rvp_btb table_cover u_table_cover (
  .clk_i, .rst_ni,
  .wr_valid (wr_valid_i),
  .wr_jumped(wr_jumped_i),
  .wr_right (wr_right_i),
  .wr_taken (wr_taken_i),
  .near     (near),
  .valid    (valid_q[wr_idx]),
  .is_strong(strong_q[wr_idx]),
  .same_tag (data_q[wr_idx][TGT_W +: TAG_W] == wr_tag)
);
