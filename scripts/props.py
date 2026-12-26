#!/usr/bin/env python3
"""Project-owned properties of the core, the timer and the wrapper of the FULL macro, by
induction (docs/spec.md section 8.4).

  props.py [--configs full tiny1 ...] [--groups rtl reg ...] [--jobs N] [--save]
  props.py --mutants [--only NAME ...] [--jobs N] [--save]

One SBY run in "prove" mode per property group and configuration, and one "cover" run per
configuration. A group counts as proven only if SBY's base case and induction both pass at the
stated k; the marker file of the run decides, not an exit status.

--mutants checks the checker: each fault of MUTANTS is put into a copy of the RTL, and the
groups named with it must no longer pass, with a counterexample from reset (FAIL), not merely
an induction that no longer closes (UNKNOWN). Run through scripts/props.sh.
"""
import argparse
import concurrent.futures as cf
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
ROOT = pathlib.Path(os.environ["RVP_WORK"]) / "props"
CONFIGS = {
    "full":  "-DRVP_FORMAL_DEPTH=3",
    "tiny1": "-DRVP_FORMAL_TINY -DRVP_FORMAL_DEPTH=1",
    "tiny2": "-DRVP_FORMAL_TINY -DRVP_FORMAL_DEPTH=2",
}
RTL = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_rvfi", "rvp_core"]
GROUPS = {                            # group: (k, macro)
    "rtl":   (3, "PROPS_RTL"),
    "reg":   (3, "PROPS_REG"),
    "pc":    (3, "PROPS_PC"),
    "insn":  (3, "PROPS_INSN -DPROPS_BUS"),
    "bus":   (3, "PROPS_BUS"),
    "trap":  (3, "PROPS_TRAP -DPROPS_BUS"),
    "csr":   (3, "PROPS_CSR -DPROPS_TRAP -DPROPS_BUS"),
    "lat":   (9, "PROPS_LAT"),
    "cover": (26, "PROPS_COVER"),
    "ccov":  (26, "PROPS_COVER_CSR -DPROPS_CSR -DPROPS_TRAP -DPROPS_BUS"),
    "lcov":  (26, "PROPS_COVER_LAT -DPROPS_LAT"),
    "timer": (2, "PROPS_TIMER"),
    "top":   (3, "PROPS_TOP"),
}
# Groups that are not about rvp_core: the property module, its RTL, and their only configuration.
OTHER = {
    "timer": ("timer_props", ["rvp_timer"], "full"),
    "top":   ("top_props", ["rvp_timer", "rvp_rst_sync", "rvp_sync2", "rvp_full_top"], "full"),
}
COVERS = ("cover", "ccov", "lcov")
# name: (file, original text, faulty text, group that has to find it)
MUTANTS = {
    "fwd_priority":   ("rvp_core", "mem_fwd_src && (exmem_q.rd == idex_q.rs1)", "mem_fwd_src && (exmem_q.rd == idex_q.rs1) && !(wb_fwd_src && (memwb_q.rd == idex_q.rs1))", "reg"),
    "no_load_use":    ("rvp_core", "assign id_wait = load_use_hold || csr_hold;", "assign id_wait = csr_hold;", "reg"),
    "no_capture":     ("rvp_core", "idex_d.op1 = ex_rs1_val;", "idex_d.op1 = idex_q.op1;", "reg"),
    "no_wb_bypass":   ("rvp_regfile", "if (we_i && (raddr2_i != 5'd0) && (raddr2_i == waddr_i)) rdata2_o = byp_data_i;", "", "reg"),
    "redirect_twice": ("rvp_core", "!older_flush && !redir_done_q;", "!older_flush;", "rtl"),
    "redirect_flag":  ("rvp_core", "redir_done_q <= idex_q.valid && !ex_adv && !flush;", "redir_done_q <= 1'b0;", "rtl"),
    "x0_operand":     ("rvp_core", "if (idex_q.rs1 == 5'd0) begin", "if (1'b0) begin", "reg"),
    "redirect_wrong": ("rvp_core", "!ex_target[1] && !older_flush && !redir_done_q;", "!ex_target[1] && !redir_done_q;", "rtl"),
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
    # CSRs, traps and interrupts
    "e_csr_register": ("rvp_decode", "(use_rd  && insn_i[11])", "(use_rd  && insn_i[11] && (ctrl.cls != rvp_pkg::CLS_CSR))", "csr"),
    "csr_ro_write":   ("rvp_decode", "legal    = csr_legal;", "legal    = 1'b1;", "trap"),
    "csr_no_hold":    ("rvp_core", "assign id_wait = load_use_hold || csr_hold;", "assign id_wait = load_use_hold;", "csr"),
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
    "timer_ready":    ("rvp_full_top", "assign core_req_ready   = sel_timer || dmem_req_ready_i;", "assign core_req_ready   = dmem_req_ready_i;", "top"),
    "merge_source":   ("rvp_full_top", "assign core_rsp_err   = tmr_rsp_valid ? tmr_rsp_err : dmem_rsp_err_i;", "assign core_rsp_err   = tmr_rsp_err || dmem_rsp_err_i;", "top"),
    "irq_slow":       ("rvp_core", "assign id_adv  = id_valid && ", "assign id_adv  = id_valid && !(irq_req && (csr_trace_old.mcycle[2:0] != 3'd0)) && ", "lat"),
}
TIMEOUT = 900
MUTANT_DEPTH = 24


# How many assertions (covers in the group "cover") the elaborated design holds. A wrong macro
# name or a file left out would otherwise remove some without a sound.
COUNTS = {(c, g): n for c, row in {
    "full": (64, 106, 72, 83, 74, 92, 155, 68, 17, 18, 5, 8, 19),
    "tiny1": (58, 84, 66, 75, 68, 84, 147, 62, 17, 18, 5),
    "tiny2": (59, 85, 67, 77, 69, 86, 149, 63, 17, 18, 5),
}.items() for g, n in zip(("rtl", "reg", "pc", "insn", "bus", "trap", "csr", "lat", "cover", "ccov", "lcov", "timer", "top"), row)}


def run(config, group, mutant=None):
    k, macro = GROUPS[group]
    d = ROOT / (f"mutants/{mutant}" if mutant else config)
    d.mkdir(parents=True, exist_ok=True)
    name = f"{group}"
    top, rtl, _ = OTHER.get(group, ("core_props", RTL, None))
    files = [REPO / "rtl" / f"{m}.sv" for m in rtl] + [REPO / "tb/bus_checker.sv", REPO / f"formal/props/{top}.sv"]
    src = d / "src"
    src.mkdir(exist_ok=True)
    for f in files:
        shutil.copy(f, src / f.name)
    if mutant:
        module, old, new, _ = MUTANTS[mutant]
        text = (src / f"{module}.sv").read_text()
        if text.count(old) != 1:
            raise SystemExit(f"props.py: mutant {mutant}: the text to replace occurs {text.count(old)} times")
        (src / f"{module}.sv").write_text(text.replace(old, new))
        k = MUTANT_DEPTH
        # An interrupt needs two CSR writes first, so its faults show late. With one-cycle memories
        # the search is quick, and a counterexample found there is one all the same.
        if mutant.startswith("irq_") and group != "lat":
            macro += " -DPROPS_ZERO_WAIT"
    cover = group in COVERS
    mode = "bmc" if mutant else "cover" if cover else "prove"
    # "check -assert" stops on a wire without a driver, which is what a misspelt
    # hierarchical name would be.
    (d / f"{name}.sby").write_text(
        f"[options]\nmode {mode}\ndepth {k}\n\n[engines]\nsmtbmc boolector\n\n[script]\n"
        "read_verilog -formal -sv " + ("" if group in OTHER else "-DRVP_RVFI ") + f"-DRVP_ASSERT -D{macro} {CONFIGS[config]} "
        + " ".join(f.name for f in files)
        + f"\nprep -flatten -nordff -top {top}\ncheck -assert\n"
        # Cover runs carry no assertion. A mutant has to be found by the properties themselves,
        # so the statements that only help the induction (names starting with i_) are removed.
        + ("chformal -assert -remove\n" if cover else "chformal -assert -remove c:i_* c:*.i_*\n" if mutant else "")
        + f"tee -o count.txt select -count t:$check r:FLAVOR={'cover' if cover else 'assert'} %i\n\n[files]\n"
        + "\n".join(f"src/{f.name}" for f in files) + "\n")
    t = time.time()
    shutil.rmtree(d / name, ignore_errors=True)
    try:
        subprocess.run(["sby", "-f", f"{name}.sby"], cwd=d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       stdin=subprocess.DEVNULL, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        pass
    marker = [m for m in ("PASS", "FAIL", "UNKNOWN", "TIMEOUT", "ERROR") if (d / name / m).exists()]
    verdict = marker[0] if len(marker) == 1 else "NO MARKER"
    count = re.search(r"(\d+)", (d / name / "src/count.txt").read_text()) if (d / name / "src/count.txt").exists() else None
    return config, group, k, verdict, count.group(1) if count else "?", time.time() - t


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--configs", nargs="*", default=list(CONFIGS), choices=list(CONFIGS))
    ap.add_argument("--groups", nargs="*", default=list(GROUPS), choices=list(GROUPS))
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS", "5")))
    ap.add_argument("--mutants", action="store_true")
    ap.add_argument("--only", nargs="*", default=list(MUTANTS), choices=list(MUTANTS), help="with --mutants: these faults only")
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    if args.save and not args.mutants and (len(args.configs) < len(CONFIGS) or len(args.groups) < len(GROUPS)):
        raise SystemExit("props.py: --save needs every group and configuration")
    if args.save and args.mutants and len(args.only) < len(MUTANTS):
        raise SystemExit("props.py: --save needs every fault")
    head = provenance.rtl_tree()
    lines, bad = [], 0
    if args.mutants:
        jobs = [("tiny2" if m.startswith("e_") else "full", v[3], m) for m, v in MUTANTS.items() if m in args.only]
        lines.append(f"# {'fault':16s} {'group':6s} {'result':8s} first counterexample")
    else:
        jobs = [(c, g, None) for c in args.configs for g in args.groups if OTHER.get(g, (0, 0, c))[2] == c]
        lines.append(f"# {'config':6s} {'group':6s} {'k':>3s} {'statements':>10s} {'result':8s} {'seconds':>7s}")
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda a: run(*a), jobs))
    for (c, g, mutant), (_, _, k, verdict, n, secs) in zip(jobs, rows):
        logfile = (ROOT / f"mutants/{mutant}" if mutant else ROOT / c) / g / "logfile.txt"
        log = logfile.read_text() if logfile.exists() else ""
        if mutant:
            hit = re.search(r"failed assertion \S*?([ap]_\w+) at .*? step (\d+)", log)
            ok = verdict == "FAIL" and hit is not None
            lines.append(f"  {mutant:16s} {g:6s} {verdict:8s} " + (f"{hit.group(1)} at step {hit.group(2)}" if hit else "none"))
        else:
            ok = verdict == "PASS" and n == str(COUNTS.get((c, g)))
            if verdict == "PASS" and not ok:
                print(f"   {c}/{g}: {n} statements in the design, {COUNTS.get((c, g))} expected")
            lines.append(f"  {c:6s} {g:6s} {k:3d} {n:>10s} {verdict:8s} {secs:7.0f}")
            if g in COVERS:
                steps = {m.group(2): int(m.group(1)) for m in re.finditer(r" Reached cover statement in step (\d+) at core_props: ([\w.\[\]\\]*c_\w+)", log)}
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
                f"# counterexample from reset within {MUTANT_DEPTH} cycles.\n" if args.mutants else
                "Project-owned properties (formal/props/core_props.sv). PASS in a group other than cover means proven\n"
                "# by k-induction (SBY prove mode, smtbmc boolector) for the stated k, without a depth limit.\n")
        out.write_text(f"# {what}# git tree of rtl/: {head}\n" + "\n".join(lines) + "\n", newline="\n")
    return 1 if bad or not rows else 0


if __name__ == "__main__":
    sys.exit(main())
