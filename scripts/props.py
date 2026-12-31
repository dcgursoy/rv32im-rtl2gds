#!/usr/bin/env python3
"""Project-owned properties of the core, the timer and the wrapper of the FULL macro, by
induction (docs/spec.md section 8.4).

  props.py [--configs full tiny1 ...] [--groups rtl reg ...] [--jobs N] [--save]
  props.py --mutants [--only NAME ...] [--jobs N] [--save]

One SBY run in "prove" mode per property group and configuration, and one "cover" run per
configuration. A group counts as proven only if SBY's base case and induction both pass at the
stated k; the marker file of the run decides, not an exit status.

--mutants checks the checker: each fault of MUTANTS is put into a copy of the RTL, and the
group named with it must no longer pass, with a counterexample from reset (FAIL), not merely
an induction that no longer closes (UNKNOWN). Only the group's own statements count (not_own). Run through scripts/props.sh.
"""
import argparse
import concurrent.futures as cf
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
RF = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-formal"
ROOT = pathlib.Path(os.environ["RVP_WORK"]) / "props"
CONFIGS = {
    "full":  "-DRVP_FORMAL_DEPTH=3",
    "tiny1": "-DRVP_FORMAL_TINY -DRVP_FORMAL_DEPTH=1",
    "tiny2": "-DRVP_FORMAL_TINY -DRVP_FORMAL_DEPTH=2",
    # FULL with a branch target buffer, which formal/props/btb_oracle.sv stands in for
    "btb":   "-DRVP_FORMAL_DEPTH=3 -DRVP_FORMAL_BTB=16 -DRVP_FORMAL_BTB_ON",
}
RTL = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_btb", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_rvfi", "rvp_core"]
GROUPS = {                            # group: (k, macro)
    "rtl":   (3, "PROPS_RTL"),
    "reg":   (3, "PROPS_REG"),
    "pc":    (3, "PROPS_PC"),
    "insn":  (3, "PROPS_INSN -DPROPS_BUS"),
    "bus":   (3, "PROPS_BUS"),
    "trap":  (3, "PROPS_TRAP -DPROPS_BUS"),
    "csr":   (3, "PROPS_CSR -DPROPS_TRAP -DPROPS_BUS"),
    "lat":   (9, "PROPS_LAT"),
    "sem":   (3, "PROPS_SEM"),
    "live":  (0, "PROPS_LIVE"),       # k and the bound: see LIVE_MAX
    "cover": (26, "PROPS_COVER"),
    "ccov":  (26, "PROPS_COVER_CSR -DPROPS_CSR -DPROPS_TRAP -DPROPS_BUS"),
    "lcov":  (26, "PROPS_COVER_LAT -DPROPS_LAT"),
    "scov":  (46, "PROPS_COVER_SEM -DPROPS_SEM"),
    "vcov":  (32, "PROPS_COVER_LIVE -DPROPS_LIVE"),
    "timer": (2, "PROPS_TIMER"),
    "top":   (3, "PROPS_TOP"),
    "bridge": (2, "PROPS_BRIDGE"),
    "bcov":  (330, "FV_COVER"),
    "btb":   (2, "PROPS_BTB"),
    "btbcov": (12, "PROPS_COVER_BTB"),
    "guess": (3, "PROPS_GUESS"),
}
# Groups that are not about rvp_core: the property module, its RTL, and their only configuration.
OTHER = {
    "timer": ("timer_props", ["rvp_timer"], "full"),
    "top":   ("top_props", ["rvp_timer", "rvp_rst_sync", "rvp_sync2", "rvp_full_top"], "full"),
    "bridge": ("bridge_props", ["rvp_qspi_bridge"], "tiny1"),
    "bcov":  ("bridge_props", ["rvp_qspi_bridge"], "tiny1"),
    "btb":   ("btb_props", ["rvp_btb"], "btb"),               # the buffer itself, not what stands in for it
    "btbcov": ("btb_props", ["rvp_btb"], "btb"),
}
BTB_ONLY = ("guess",)                 # groups of the core that only the configuration btb has
CORE_OWN = ("reg", "pc", "insn", "bus", "trap", "csr", "lat", "sem", "live", "guess")     # groups with statements of their own in core_props.sv
COVERS = ("cover", "ccov", "lcov", "scov", "vcov", "bcov", "btbcov")
# Group "live": the most cycles without a commit, outside a multiply or divide, when a request waits
# at most two cycles and a response takes at most three. Group "vcov" reaches each of them.
LIVE_MAX = {"full": 17, "tiny1": 17, "tiny2": 14, "btb": 17}
# name: (file, original text, faulty text, group that has to find it)
MUTANTS = {
    "fwd_priority":   ("rvp_core", "if (fwd1_mem_q) begin", "if (fwd1_mem_q && !fwd1_wb_q) begin", "reg"),
    "no_load_use":    ("rvp_core", "assign id_wait = load_use_hold || csr_hold;", "assign id_wait = csr_hold;", "reg"),
    "no_capture":     ("rvp_core", "idex_d.op1 = ex_rs1_val;", "idex_d.op1 = idex_q.op1;", "reg"),
    "no_wb_bypass":   ("rvp_regfile", "if (we_i && (raddr2_i != 5'd0) && (raddr2_i == waddr_i)) rdata2_o = byp_data_i;", "", "reg"),
    "redirect_twice": ("rvp_core", "ex_first = !older_flush && !redir_done_q;", "ex_first = !older_flush;", "rtl"),
    "redirect_flag":  ("rvp_core", "redir_done_q <= idex_q.valid && !ex_adv && !flush;", "redir_done_q <= 1'b0;", "rtl"),
    "x0_operand":     ("rvp_core", "(id_rs1 == 5'd0) ? 32'd0 : rf_rdata1", "rf_rdata1", "sem"),
    "x0_forward":     ("rvp_core", "assign fwd1_mem = idex_q.valid  && (idex_q.rd  != 5'd0) &&", "assign fwd1_mem = idex_q.valid  &&", "sem"),
    "redirect_wrong": ("rvp_core", "ex_first = !older_flush && !redir_done_q;", "ex_first = !redir_done_q;", "rtl"),
    "keep_discarded": ("rvp_fetch", "disc_d = out_q - CW'(rsp_take) + CW'(xfer_disc);", "disc_d = out_q - CW'(rsp_take);", "insn"),
    "keep_stale":     ("rvp_fetch", "assign push      = rsp_take && (disc_q == '0) && !redirect;", "assign push      = rsp_take && !redirect;", "insn"),
    "wrong_head_pc":  ("rvp_fetch", "head_pc_d = target;", "head_pc_d = fetch_pc_q;", "pc"),
    "s1_older_flush": ("rvp_core", "ex_is_mem && !ex_misaligned && !older_flush;", "ex_is_mem && !ex_misaligned;", "bus"),
    "s1_error":       ("rvp_core", "(!mem_pending || (dmem_rsp_valid_i && !dmem_rsp_err_i));", "(!mem_pending || dmem_rsp_valid_i);", "bus"),
    # Not usable as a fault: imem_req_valid_o = new_req without "held_q ||". It changes nothing,
    # because the free place a waiting request was made for cannot be taken before it transfers.
    "request_moves":  ("rvp_fetch", "assign addr_early    = held_q     ? hold_addr_q :", "assign addr_early    =", "rtl"),
    "fence_i_plain":  ("rvp_core", "is_flush_class = (cls == rvp_pkg::CLS_FENCEI) ||", "is_flush_class =", "trap"),
    "flush_target":   ("rvp_core", "flush_target = memwb_q.pc + 30'd1;", "flush_target = memwb_q.pc + 30'd2;", "trap"),
    "shift_funct7":   ("rvp_decode", "3'b101:  legal = (funct7 == 7'b0000000) || (funct7 == 7'b0100000);", "3'b101:  legal = 1'b1;", "trap"),
    "e_register":     ("rvp_decode", "(use_rd  && insn_i[11])", "1'b0", "trap"),
    # What an instruction computes
    "sra_fill":       ("rvp_alu", "(op_i == rvp_pkg::ALU_SRA) && a_i[31]", "1'b0", "sem"),
    "slt_overflow":   ("rvp_alu", "(a_i[31] == b_i[31]) ? sum[31] : a_i[31]", "sum[31]", "sem"),
    "bgeu_signed":    ("rvp_core", "ex_cond = !ex_ltu;", "ex_cond = !ex_lt;", "sem"),
    "lbu_signed":     ("rvp_core", "{24{!exmem_q.funct3[2] && load_byte[7]}}", "{24{load_byte[7]}}", "sem"),
    "lh_half":        ("rvp_core", "load_half = exmem_q.result[1] ?", "load_half = exmem_q.result[0] ?", "sem"),
    "sb_lane":        ("rvp_core", "ex_strb  = 4'b0001 << ex_addr[1:0];", "ex_strb  = 4'b0001;", "sem"),
    "wait_forgotten": ("rvp_core", "exmem_d.valid = idex_q.valid && !ex_wait;", "exmem_d.valid = idex_q.valid;", "rtl"),
    "bubble_valid":   ("rvp_core", "idex_d.valid = id_adv;", "idex_d.valid = id_valid && !flush;", "rtl"),
    "jal_offset":     ("rvp_core", "id_insn[3] ? {id_insn[19:12], id_insn[20]}", "id_insn[3] ? {id_insn[19:12], id_insn[31]}", "sem"),
    "jalr_misalign":  ("rvp_core", "assign ex_exc_target = ex_ct_taken && ex_target[1];", "assign ex_exc_target = ex_ct_taken && ex_target[1] && (idex_q.ctrl.ct != rvp_pkg::CT_JALR);", "sem"),
    "md_operand":     ("rvp_core", ".b_i     (ex_rs2_val)", ".b_i     (idex_q.op2)", "sem"),
    # CSRs, traps and interrupts
    "jalr_bit0":      ("rvp_core", "{ex_addr[31:1], 1'b0}", "ex_addr", "csr"),
    "e_csr_register": ("rvp_decode", "(use_rd  && insn_i[11])", "(use_rd  && insn_i[11] && (ctrl.cls != rvp_pkg::CLS_CSR))", "trap"),
    "csr_ro_write":   ("rvp_decode", "legal    = csr_legal;", "legal    = 1'b1;", "trap"),
    "csr_no_hold":    ("rvp_core", "assign id_wait = load_use_hold || csr_hold;", "assign id_wait = load_use_hold;", "csr"),
    "csr_hold_short": ("rvp_core", "(memwb_q.valid && (memwb_q.cls     == rvp_pkg::CLS_CSR));", "1'b0;", "csr"),
    "csr_new_value":  ("rvp_core", "(memwb_q.cls == rvp_pkg::CLS_CSR) ? csr_rdata : memwb_q.result", "memwb_q.result", "csr"),
    "csr_clear":      ("rvp_csr", "csr_wdata = csr_rdata_o & ~wb_result_i;", "csr_wdata = ~wb_result_i;", "csr"),
    "trap_mpie":      ("rvp_csr", "mpie_d        = mie_q;", "mpie_d        = 1'b1;", "csr"),
    "trap_mtval":     ("rvp_csr", "if (trap_irq || (wb_cause_i == rvp_pkg::CAUSE_ECALL_M)) begin", "if (trap_irq) begin", "csr"),
    "mret_mie":       ("rvp_csr", "mie_d  = mpie_q;", "mie_d  = 1'b1;", "csr"),
    "inst_on_trap":   ("rvp_csr", "assign retire   = wb_valid_i && !trap;", "assign retire   = wb_valid_i;", "csr"),
    "cycle_write":    ("rvp_csr", "mcycle_d   = {mcycle_q[63:32], csr_wdata};", "mcycle_d   = {mcycle_q[63:32], csr_wdata + 32'd1};", "csr"),
    "irq_priority":   ("rvp_csr", "end else if (pend_soft) begin", "end else if (pend_soft && !pend_timer) begin", "csr"),
    "irq_cause_late": ("rvp_csr", "mcause_code_d = wb_cause_i;", "mcause_code_d = trap_irq ? irq_cause_o : wb_cause_i;", "csr"),
    "irq_mepc":       ("rvp_csr", "mepc_d        = wb_pc_i;", "mepc_d        = trap_irq ? wb_pc_i + 30'd1 : wb_pc_i;", "pc"),
    "irq_executes":   ("rvp_core", "if (irq_req) begin", "if (irq_req && (id_ctrl.cls != rvp_pkg::CLS_STORE)) begin", "csr"),
    "irq_no_flush":   ("rvp_core", "(cls == rvp_pkg::CLS_EXC)    || (cls == rvp_pkg::CLS_IRQ);", "(cls == rvp_pkg::CLS_EXC);", "pc"),
    "timer_one_late": ("rvp_timer", "irq_timer_q <= (mtime_q >= mtimecmp_q);", "irq_timer_q <= (mtime_q > mtimecmp_q);", "timer"),
    "time_high_adds": ("rvp_timer", "if (we) mtime_d = {merge(mtime_q[63:32], req_wdata_i, req_strb_i), mtime_q[31:0]};", "if (we) mtime_d[63:32] = merge(mtime_q[63:32], req_wdata_i, req_strb_i);", "timer"),
    "region_size":    ("rvp_full_top", "(dmem_req_addr_o[31:16] == TIMER_BASE[31:16]);", "(dmem_req_addr_o[31:17] == TIMER_BASE[31:17]);", "top"),
    "timer_ready":    ("rvp_full_top", "assign core_req_ready = dmem_req_ready_i || tmr_wait_q;", "assign core_req_ready = dmem_req_ready_i;", "top"),
    "merge_source":   ("rvp_full_top", "assign core_rsp_err   = tmr_rsp_valid ? tmr_rsp_err : dmem_rsp_err_i;", "assign core_rsp_err   = tmr_rsp_err || dmem_rsp_err_i;", "top"),
    "soft_lost":      ("rvp_full_top", ".irq_soft_i      (irq_soft),", ".irq_soft_i      (1'b0),", "top"),
    "error_hangs":    ("rvp_core", "assign mem_wait    = mem_pending && !dmem_rsp_valid_i;", "assign mem_wait    = mem_pending && !(dmem_rsp_valid_i && !dmem_rsp_err_i);", "live"),
    "irq_slow":       ("rvp_core", "assign id_adv  = id_valid && ", "assign id_adv  = id_valid && !(irq_req && (csr_trace_old.mcycle[2:0] != 3'd0)) && ", "lat"),
    # The serial-memory bridge
    "ram_cut_read":   ("rvp_qspi_bridge", "sck_d = op_ram_rd;", "sck_d = 1'b0;", "bridge"),
    "ram_left_open":  ("rvp_qspi_bridge", "S_CLOSE: st_d = S_GAP;", "S_CLOSE: st_d = i_req_valid_i ? S_GAP : S_CLOSE;", "bridge"),
    "fetch_first":    ("rvp_qspi_bridge", "end else if (d_req_valid_i) begin", "end else if (d_req_valid_i && !i_req_valid_i) begin", "bridge"),
    "no_gap":         ("rvp_qspi_bridge", "S_GAP: begin\n        st_d = S_IDLE;", "S_GAP: begin\n        st_d = init ? S_IDLE : S_CMD;", "bridge"),
    "past_the_end":   ("rvp_qspi_bridge", "if ((i_req_addr_i == strm_q) && !strm_zero) begin", "if (i_req_addr_i == strm_q) begin", "bridge"),
    "early_data_oe":  ("rvp_qspi_bridge", "oe_sd0_d  = !strm_zero;", "oe_sd0_d  = 1'b1;", "bridge"),
    "wrap_short":     ("rvp_qspi_bridge", "((op_q == OP_F16) || (op_q == OP_WRAP)) ? 5'd15", "(op_q == OP_F16) ? 5'd15", "bridge"),
    "write_length":   ("rvp_qspi_bridge", "(d_req_strb_i[3:2] == 2'b11)) ? 5'd3 : 5'd1);", "(d_req_strb_i[3:2] == 2'b11)) ? 5'd3 : 5'd3);", "bridge"),
    "read_lane":      ("rvp_qspi_bridge", "smp_first = rd_single ? (cnt_q[2:0] == 3'd0) : !cnt_q[0];", "smp_first = rd_single ? (cnt_q[2:0] == 3'd0) : cnt_q[0];", "bridge"),
    # The branch target buffer, first in the core (the buffer is formal/props/btb_oracle.sv), then on its own
    "btb_no_undo":    ("rvp_core", "redirect = ex_check && id_jumped;", "redirect = 1'b0;", "pc"),
    "btb_any_target": ("rvp_core", "ex_right = id_jumped && (id_pc == idex_q.imm[31:2]);", "ex_right = id_jumped;", "pc"),
    "btb_undo_where": ("rvp_core", "redirect_target = ex_ct_taken ? ex_target[31:2] : ex_seq;", "redirect_target = ex_target[31:2];", "pc"),
    "btb_jalr_guess": ("rvp_core", "ex_ct_taken && (idex_q.ctrl.ct != rvp_pkg::CT_JALR) && !ex_target[1];", "ex_ct_taken && !ex_target[1];", "pc"),
    "btb_two_jumps":  ("rvp_fetch", "(room && !(hit && jump_q))", "room", "insn"),
    "btb_jump_lost":  ("rvp_fetch", "jump_leaves = jump_now && jump_head && id_pop_i;", "jump_leaves = jump_q && jump_head && id_pop_i;", "insn"),
    "btb_jump_early": ("rvp_fetch", "((count_q + out_q - disc_q) == CW'(1));", "1'b1;", "insn"),
    "btb_jump_stays": ("rvp_fetch", "jump_q      <= jump_now && !jump_leaves && !redirect;", "jump_q      <= jump_now && !jump_leaves;", "insn"),
    "btb_follow_old": ("rvp_fetch", "follow_q    <= xfer_kept || (follow_q && !redirect);", "follow_q    <= xfer_kept || follow_q;", "rtl"),
    "btb_held_moves": ("rvp_fetch", "predict  = new_req && hit && !held_q && !redirect;", "predict  = new_req && hit && !redirect;", "rtl"),
    "btb_low_bits":   ("rvp_core", "(id_pc == idex_q.imm[31:2])", "(id_pc[13:2] == idex_q.imm[13:2])", "pc"),
    "btb_flag_lost":  ("rvp_fetch", "jumped_q    <= jump_leaves;", "jumped_q    <= jump_leaves && jump_q;", "pc"),
    "btb_disc_count": ("rvp_fetch", "((count_q + out_q - disc_q) == CW'(1))", "((count_q + out_q) == CW'(1))", "insn"),
    # Of these only the time suffers
    "btb_undo_right": ("rvp_core", "redirect = ex_check && !ex_target[1] && !(ex_go && ex_right);", "redirect = ex_check && !ex_target[1];", "guess"),
    "btb_wr_always":  ("rvp_core", ".wr_valid_i (ex_check),", ".wr_valid_i (idex_q.valid && !is_flush_class(idex_q.ctrl.cls) && !older_flush),", "guess"),
    "btb_wr_dropped": ("rvp_core", ".wr_valid_i (ex_check),", ".wr_valid_i (idex_q.valid && !is_flush_class(idex_q.ctrl.cls) && !redir_done_q),", "guess"),
    "btb_wr_where":   ("rvp_core", ".wr_seq_i   (ex_seq),", ".wr_seq_i   (idex_q.pc),", "guess"),
    "btb_wr_right":   ("rvp_core", ".wr_right_i (ex_right),", ".wr_right_i (1'b0),", "guess"),
    "btb_idle":       ("rvp_fetch", "(room && !(hit && jump_q))", "(room && !(follow_q && jump_q))", "guess"),
    "btb_after_wait": ("rvp_fetch", "follow_q    <= xfer_kept || (follow_q && !redirect);", "follow_q    <= (xfer_kept && !held_q) || (follow_q && !xfer_kept && !redirect);", "guess"),
    "btb_flag_early": ("rvp_fetch", "jumped_q    <= jump_leaves;", "jumped_q    <= jump_leaves || (jump_q && id_pop_i);", "guess"),
    "btb_late_target": ("rvp_fetch", "assign out_room = out_q < CW'(FETCH_DEPTH);", "assign out_room = out_q < CW'(FETCH_DEPTH - 1);", "guess"),
    "btb_tag":        ("rvp_btb", "valid_q[rd_idx] && (tag == rd_tag);", "valid_q[rd_idx];", "btb"),
    "btb_far":        ("rvp_btb", "!wr_right_i && near;", "!wr_right_i;", "btb"),
    "btb_strong":     ("rvp_btb", "replace = enter && !strong_q[wr_idx];", "replace = enter;", "btb"),
    "btb_kept":       ("rvp_btb", "if (!strong_q[wr_idx]) valid_q[wr_idx] <= enter;", "if (enter) valid_q[wr_idx] <= 1'b1;", "btb"),
    "answer_unasked": ("rvp_qspi_bridge", "d_rsp_valid_q <= d_done && d_req_valid_i;", "d_rsp_valid_q <= d_done || (i_done && d_req_valid_i);", "bridge"),
}
TIMEOUT = 900
TIMEOUTS = {"scov": 3600, "live": 10800}  # a divide needs 42 cycles from reset; live takes ten minutes, but on a busy machine it has been stopped after an hour, in its last step
LISTENER = ("a_fl_frame", "a_fl_word", "a_ram_frame", "a_ram_word", "a_rdata_i", "a_rdata_d")     # formal/bridge/bridge_props.sv
LISTENER_FAULTS = ("wrap_short", "write_length", "read_lane")
MUTANT_DEPTH = 24
BRIDGE_DEPTH = 400                        # the start-up alone takes some 210 cycles


# How many assertions (covers in the group "cover") the elaborated design holds. A wrong macro
# name or a file left out would otherwise remove some without a sound.
COUNTS = {(c, g): n for c, row in {
    "full":  (83, 127, 91, 102, 93, 108, 171, 87, 140, 89, 17, 18, 5, 49, 1, 8, 24),
    "tiny1": (75, 103, 83, 92, 85, 100, 163, 79, 130, 81, 17, 18, 5, 41, 1),
    "tiny2": (77, 105, 85, 95, 87, 102, 165, 81, 132, 83, 17, 18, 5, 41, 1),
    "btb":   (83, 127, 91, 102, 93, 108, 171, 87, 140, 89, 24, 18, 5, 49, 1),
}.items() for g, n in zip(GROUPS, row)} | {("tiny1", "bridge"): 85, ("tiny1", "bcov"): 7, ("btb", "btb"): 35, ("btb", "btbcov"): 30, ("btb", "guess"): 100}


def put(path, data):
    """Writes a file that several groups share. SBY copies these files while other groups start, so
    one that is already right is left alone, and a new one appears complete."""
    if not path.exists() or path.read_bytes() != data:
        part = path.with_name(f"{path.name}.{threading.get_ident()}")
        part.write_bytes(data)
        part.replace(path)


def isa_model(src, isa):
    """riscv-formal's instruction check and models, unmodified, as one file for the group "sem".
    RISCV_FORMAL_ALTOPS puts its substitute functions for multiply and divide into the models,
    and into rvp_muldiv."""
    insns = (RF / f"insns/isa_{isa}.txt").read_text().split()
    names = [f"insns/insn_{i}.v" for i in insns] + [f"insns/isa_{isa}.v", "checks/rvfi_insn_check.sv"]
    for f in ["checks/rvfi_macros.vh"] + names:
        put(src / pathlib.Path(f).name, (RF / f).read_bytes())
    defines = ["RISCV_FORMAL", "RISCV_FORMAL_NRET 1", "RISCV_FORMAL_XLEN 32", "RISCV_FORMAL_ILEN 32",
               "RISCV_FORMAL_CHANNEL_IDX 0", "RISCV_FORMAL_ALIGNED_MEM", "RISCV_FORMAL_MEM_FAULT",
               "RISCV_FORMAL_ALTOPS", f"RISCV_FORMAL_INSN_MODEL rvfi_isa_{isa}"]
    put(src / "isa_model.sv", ("".join(f"`define {d}\n" for d in defines) +
                               "".join(f'`include "{pathlib.Path(f).name}"\n' for f in ["checks/rvfi_macros.vh"] + names)).encode())
    put(src / "isa_covers.svh", "".join(
        f"(* hierconn *) wire \\u_xw.spec_insn_{i}_valid ;\n"
        f"always @(posedge clk_i) if (rst_ni) c_x_{i}: cover (\\u_xw.spec_insn_{i}_valid && xw_regs && !rvfi_trap);\n"
        for i in insns).encode())
    return [pathlib.Path(f).name for f in ["checks/rvfi_macros.vh"] + names] + ["isa_covers.svh"]


def not_own(group):
    """The assertions that a fault meant for this group of the core must not be found by, as patterns for "chformal": those in
    the RTL and in the protocol checker, which are the group "rtl", and the statements of the other groups that this
    one is built with. What is left are the p_ statements between `ifdef PROPS_<GROUP> and its `endif."""
    own, block, depth = set(), None, 0
    for line in (REPO / "formal/props/core_props.sv").read_text().splitlines():
        if re.match(r"\s*`if", line):
            depth += 1
            if depth == 1:
                block = line.split()[1]
        elif re.match(r"\s*`endif", line):
            depth -= 1
            block = block if depth else None
        for name in re.findall(r"\b(p_\w+) *: *assert", line):
            if block is None:
                raise SystemExit(f"props.py: {name} belongs to no group")
            if block != f"PROPS_{group.upper()}":
                own.add(name)
    return ["a_*", "*.a_*", *sorted(own)]


def finished(d, name):
    """The marker and the run time of an earlier run in d/name, if SBY's own copies of its
    configuration and of every source file are identical to what would run now."""
    old = d / name
    marker = [m for m in ("PASS", "FAIL") if (old / m).exists()]
    if len(marker) != 1 or (old / "config.sby").read_bytes() != (d / f"{name}.sby").read_bytes():
        return None
    files = (d / f"{name}.sby").read_text().split("[files]\n")[1].split()
    if any((old / f).read_bytes() != (d / f).read_bytes() for f in files):
        return None
    return float((old / "status").read_text().split()[2])


def run(config, group, mutant=None, reuse=False):
    k, macro = GROUPS[group]
    d = ROOT / (f"mutants/{mutant}" if mutant else config)
    d.mkdir(parents=True, exist_ok=True)
    name = f"{group}"
    top, rtl, _ = OTHER.get(group, ("core_props", RTL, None))
    files = [REPO / "formal/props/btb_oracle.sv" if config == "btb" and m == "rvp_btb" and group not in OTHER else REPO / "rtl" / f"{m}.sv" for m in rtl]
    files += [REPO / "tb/bus_checker.sv"]
    files += [REPO / "tb/bridge_pin_props.sv", REPO / "formal/bridge/bridge_props.sv"] if top == "bridge_props" else [REPO / f"formal/props/{top}.sv"]
    src = d / "src"
    src.mkdir(exist_ok=True)
    for f in files:
        put(src / f.name, f.read_bytes())
    files, extra = [f.name for f in files], []
    if top == "btb_props":              # its statements look inside the module, see there
        inside = (REPO / "formal/props/btb_inside.svh").read_text()
        put(src / "rvp_btb.sv", (REPO / "rtl/rvp_btb.sv").read_text().replace("\nendmodule\n", "\n" + inside + "endmodule\n").encode())
    if group in ("sem", "scov"):
        isa = "rv32i" if config.startswith("tiny") else "rv32im"
        extra = isa_model(src, isa)
        files.insert(0, "isa_model.sv")
        macro += f" -DRISCV_FORMAL_ALTOPS -DPROPS_ISA_MODEL=rvfi_isa_{isa}"
    if group in ("live", "vcov"):
        k = k or LIVE_MAX[config] + 2
        macro += f" -DPROPS_LIVE_MAX={LIVE_MAX[config]}"
    if mutant:
        module, old, new, _ = MUTANTS[mutant]
        text = (src / f"{module}.sv").read_text()
        if text.count(old) != 1:
            raise SystemExit(f"props.py: mutant {mutant}: the text to replace occurs {text.count(old)} times")
        (src / f"{module}.sv").write_text(text.replace(old, new))
        k = BRIDGE_DEPTH if group == "bridge" else MUTANT_DEPTH
        # An interrupt needs two CSR writes first, and a hang shows only after more cycles without a
        # commit than are ever legal. With one-cycle memories the search for such late faults is
        # quick, and a counterexample found there is one all the same.
        if (mutant.startswith("irq_") and group != "lat") or group == "live":
            macro += " -DPROPS_ZERO_WAIT"
    cover = group in COVERS
    mode = "bmc" if mutant else "cover" if cover else "prove"
    engine = "abc bmc3" if mutant and group == "bridge" else "smtbmc boolector"
    # "check -assert" stops on a wire without a driver, which is what a misspelt
    # hierarchical name would be.
    (d / f"{name}.sby").write_text(
        f"[options]\nmode {mode}\ndepth {k}\n\n[engines]\n{engine}\n\n[script]\n"
        "read_verilog -formal -sv " + ("" if group in OTHER else "-DRVP_RVFI ") + f"-DRVP_ASSERT -D{macro} {CONFIGS[config]} "
        + " ".join(files)
        # Yosys makes a ROM of a case table. In the induction step the contents of a ROM would be
        # arbitrary, so it is turned back into logic.
        + f"\nprep -flatten -nordff -top {top}\nmemory_map -rom-only\ncheck -assert\n"
        # Cover runs carry no assertion. A mutant has to be found by the properties themselves,
        # so the statements that only help the induction (names starting with i_) are removed.
        # The assumption in riscv-formal's check, see core_props.sv.
        + ("chformal -assume -remove c:*u_check*\n" if extra else "")
        + ("chformal -assert -remove\n" if cover else "chformal -assert -remove c:i_* c:*.i_*\n" if mutant else "")
        + ("".join(f"chformal -assert -remove c:{n}\n" for n in not_own(group)) if mutant and group in CORE_OWN else "")
        # The statements of the listener on the pins (frames and data words) make the deep search of the bridge several times as
        # long. They stay in for the faults they are meant for. A search with fewer statements can only miss a fault.
        + ("chformal -assert -remove " + " ".join(f"c:{n}" for n in LISTENER) + "\n" if mutant and group == "bridge" and mutant not in LISTENER_FAULTS else "")
        + "tee -o assumes.txt select -count t:$check r:FLAVOR=assume %i\n"
        + f"tee -o count.txt select -count t:$check r:FLAVOR={'cover' if cover else 'assert'} %i\n\n[files]\n"
        + "\n".join(f"src/{f}" for f in files + extra) + "\n")
    t = time.time()
    secs = finished(d, name) if reuse else None
    if secs is None:
        shutil.rmtree(d / name, ignore_errors=True)
        try:
            subprocess.run(["sby", "-f", f"{name}.sby"], cwd=d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           stdin=subprocess.DEVNULL, timeout=TIMEOUTS.get(group, TIMEOUT))
        except subprocess.TimeoutExpired:
            pass
        secs = time.time() - t
    marker = [m for m in ("PASS", "FAIL", "UNKNOWN", "TIMEOUT", "ERROR") if (d / name / m).exists()]
    verdict = marker[0] if len(marker) == 1 else "NO MARKER"
    count = re.search(r"(\d+)", (d / name / "src/count.txt").read_text()) if (d / name / "src/count.txt").exists() else None
    return config, group, k, verdict, count.group(1) if count else "?", secs


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--configs", nargs="*", default=list(CONFIGS), choices=list(CONFIGS))
    ap.add_argument("--groups", nargs="*", default=list(GROUPS), choices=list(GROUPS))
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS", "5")))
    ap.add_argument("--mutants", action="store_true")
    ap.add_argument("--only", nargs="*", default=list(MUTANTS), choices=list(MUTANTS), help="with --mutants: these faults only")
    ap.add_argument("--save", action="store_true")
    ap.add_argument("--reuse", action="store_true",
                    help="take over finished runs whose configuration and sources are identical")
    args = ap.parse_args()
    if args.save and not args.mutants and (len(args.configs) < len(CONFIGS) or len(args.groups) < len(GROUPS)):
        raise SystemExit("props.py: --save needs every group and configuration")
    if args.save and args.mutants and len(args.only) < len(MUTANTS):
        raise SystemExit("props.py: --save needs every fault")
    head = provenance.rtl_tree()
    lines, bad = [], 0
    if args.mutants:
        jobs = [("tiny2" if m.startswith("e_") else "btb" if m.startswith("btb_") else "full", v[3], m) for m, v in MUTANTS.items() if m in args.only]
        lines.append(f"# {'fault':16s} {'group':6s} {'result':8s} first counterexample")
    else:
        jobs = [(c, g, None) for c in args.configs for g in args.groups if OTHER.get(g, (0, 0, c))[2] == c and (g not in BTB_ONLY or c == "btb")]
        lines.append(f"# {'config':6s} {'group':6s} {'k':>3s} {'statements':>10s} {'result':8s} {'seconds':>7s}")
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda a: run(*a, reuse=args.reuse), jobs))
    for (c, g, mutant), (_, _, k, verdict, n, secs) in zip(jobs, rows):
        logfile = (ROOT / f"mutants/{mutant}" if mutant else ROOT / c) / g / "logfile.txt"
        log = logfile.read_text() if logfile.exists() else ""
        if mutant:
            # A property of this project by its name, one of riscv-formal's check by its line.
            hit = (re.search(r"failed assertion core_props\._witness_\S* at rvfi_(insn_check\.sv:\d+)\S* step (\d+)", log) or
                   re.search(r"failed assertion .*?\b([ap]_\w+) at .*? step (\d+)", log))
            ok = verdict == "FAIL" and hit is not None
            lines.append(f"  {mutant:16s} {g:6s} {verdict:8s} " + (f"{hit.group(1)} at step {hit.group(2)}" if hit else "none"))
        else:
            ok = verdict == "PASS" and n == str(COUNTS.get((c, g)))
            if verdict == "PASS" and not ok:
                print(f"   {c}/{g}: {n} statements in the design, {COUNTS.get((c, g))} expected")
            lines.append(f"  {c:6s} {g:6s} {k:3d} {n:>10s} {verdict:8s} {secs:7.0f}")
            if g in COVERS:
                steps = {m.group(2): int(m.group(1)) for m in re.finditer(r" Reached cover statement in step (\d+) at \w+_props: ([\w.\[\]\\]*c_\w+)", log)}
                lines.append("#   first step: " + ", ".join(f"{k} {v}" for k, v in sorted(steps.items(), key=lambda t: t[1])))
        if not ok:
            bad += 1
            for text in sorted(set(re.findall(r"(?:failed assertion|ERROR:|Unreached cover statement at) .*", log)))[:20]:
                print("  ", re.sub(r" at .*/", " at ", text)[:170])
    lines.append(f"# {len(rows)} runs, {len(rows) - bad} as required")
    print("\n".join(lines))
    if args.save:
        out = REPO / "results/formal" / ("props_mutants.txt" if args.mutants else "props.txt")
        out.parent.mkdir(parents=True, exist_ok=True)
        what = ("Faults put into copies of the RTL; each has to be found by the group named, with a\n"
                f"# counterexample from reset within {MUTANT_DEPTH} cycles ({BRIDGE_DEPTH} for the bridge). In the groups of the core only\n"
                "# the statements of the group itself are checked, without the assertions in the RTL and in the protocol checker.\n" if args.mutants else
                "Project-owned properties (formal/props, formal/bridge). PASS means proven by k-induction (SBY prove mode,\n"
                "# smtbmc boolector) for the stated k, without a depth limit; in the cover groups (" + ", ".join(COVERS) + ")\n"
                "# it means that every cover statement is reached within k cycles.\n")
        out.write_text(f"# {what}# git tree of rtl/: {head}\n" + "\n".join(lines) + "\n", newline="\n")
    return 1 if bad or not rows else 0


if __name__ == "__main__":
    sys.exit(main())
