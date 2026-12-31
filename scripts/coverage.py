#!/usr/bin/env python3
"""Coverage of the regression (docs/spec.md section 8.5, docs/coverage.md).

  coverage.py [--configs C...] [--seeds A:B] [--save] [--keep]

Builds the simulators with Verilator's line, branch, expression and toggle counters and with the
functional bins of tb/func_cover.cc, runs the directed tests in every memory mode, the random
programs and, on FULL, riscv-tests, and merges the counts per configuration (rvp_full_top and
rvp_core alone together). Then

  - every functional bin that was counted has to be planned here, and every planned bin has to
    be counted or have an explanation;
  - every code point that was never reached has to have an explanation.

Explanations are rows of docs/coverage_holes.tsv. The exit status is non-zero if a hole is
unexplained, if an explained hole is not a hole, or if a test fails. --save writes
results/coverage/CONFIG.txt. Run through scripts/coverage.sh.
"""
import argparse
import collections
import concurrent.futures as cf
import os
import pathlib
import re
import shutil
import subprocess
import sys

TOP = pathlib.Path(os.environ["RVP_WORK"]) / "coverage"
os.environ["RVP_WORK"] = str(TOP)
os.environ["RVP_COVERAGE_DIR"] = str(TOP / "counts")

import provenance  # noqa: E402
import sim         # noqa: E402

REPO = sim.REPO

# --- The plan -------------------------------------------------------------------------------------
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS, STORES = ["lb", "lh", "lw", "lbu", "lhu"], ["sb", "sh", "sw"]
ALUI = ["addi", "slti", "sltiu", "xori", "ori", "andi", "slli", "srli", "srai"]
ALUR = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
MD = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
CSR_REG, CSR_IMM = ["csrrw", "csrrs", "csrrc"], ["csrrwi", "csrrsi", "csrrci"]
CSR_RW = ["mstatus", "misa", "mie", "mtvec", "mstatush", "mcountinhibit", "mscratch", "mepc", "mcause", "mtval", "mip",
          "mcycle", "minstret", "mcycleh", "minstreth", "mhpmevent", "mhpmcounter", "mhpmcounterh"]
CSR_RO = ["mvendorid", "marchid", "mimpid", "mhartid", "mconfigptr"]
VALUES = ["zero", "one", "minus1", "max", "min", "other"]
SOURCES = ["file", "through", "wb", "mem"]
WAITS = ["fetch_req", "fetch_rsp", "data_req", "data_rsp", "load_use", "csr", "muldiv"]
IRQS = ["soft", "timer", "ext"]


def plan(config):
    """The names of all bins of a configuration."""
    c = sim.params_of(config)
    md = MD if c["EXT_M"] else []
    arith2 = ALUR + BRANCHES + md
    bins = [f"insn/{i}" for i in ["lui", "auipc", "jal", "jalr", "fence", "fence_i", "mret", "wfi"] + BRANCHES + LOADS + STORES +
            ALUI + ALUR + md + CSR_REG + CSR_IMM]
    bins += [f"fwd/{i}/rs1/{s}" for i in ["jalr"] + BRANCHES + LOADS + STORES + ALUI + ALUR + md + CSR_REG for s in SOURCES]
    bins += [f"fwd/{i}/rs2/{s}" for i in BRANCHES + STORES + ALUR + md for s in SOURCES]
    bins += [f"value/{i}/rs1/{v}" for i in ALUI + arith2 for v in VALUES] + [f"value/{i}/rs2/{v}" for i in arith2 for v in VALUES]
    bins += [f"branch/{i}/{k}" for i in BRANCHES for k in ("taken", "not_taken", "forward", "backward", "equal")] + ["branch/jalr/odd_sum"]
    bins += [f"lane/{i}/{o}" for i, os_ in (("lb", 4), ("lbu", 4), ("sb", 4)) for o in range(os_)]
    bins += [f"lane/{i}/{o}" for i in ("lh", "lhu", "sh") for o in (0, 2)] + ["lane/lw/0", "lane/sw/0"]
    bins += [f"shift/{i}/by_{n}" for i in ("sll", "srl", "sra", "slli", "srli", "srai") for n in ("0", "1", "31", "other")]
    bins += [f"divide/{i}/{k}" for i in md[4:] for k in ("by_zero", "overflow")]
    bins += [f"trap/target_misaligned/{i}" for i in ["jal", "jalr"] + BRANCHES]
    bins += [f"trap/load_misaligned/{i}" for i in ("lh", "lw", "lhu")] + [f"trap/store_misaligned/{i}" for i in ("sh", "sw")]
    bins += [f"trap/load_fault/{i}" for i in LOADS] + [f"trap/store_fault/{i}" for i in STORES]
    bins += ["trap/fetch_fault", "trap/breakpoint", "trap/ecall", "trap/with_mie_0", "trap/with_mie_1", "mret/with_mpie_0", "mret/with_mpie_1"]
    bins += [f"trap/illegal/{k}" for k in ["opcode", "function", "system", "csr_absent", "csr_read_only"] + (["high_register"] if c["RV32E"] else [])]
    bins += [f"csr/{n}/{k}" for n in CSR_RW for k in ("read", "written")] + [f"csr/{n}/read" for n in CSR_RO]
    bins += [f"csrop/{i}/{k}" for i in ("csrrw", "csrrwi") for k in ("no_read", "both")]
    bins += [f"csrop/{i}/{k}" for i in ("csrrs", "csrrc", "csrrsi", "csrrci") for k in ("no_write", "both")]
    bins += ["csrdep/next", "csrdep/second"]
    displaced = ["alu", "jump", "branch", "load", "store", "csr", "fence", "fence_i", "ecall_ebreak", "mret", "wfi", "illegal", "fetch_error"]
    bins += [f"irq/{s}/displaces/{k}" for s in IRQS for k in displaced + (["muldiv"] if md else [])]
    bins += [f"irq/{s}/ex_{a}/mem_{b}" for s in IRQS for a in ("empty", "moves", "waits") for b in ("empty", "moves", "waits")]
    bins += [f"irq/withdrawn/during_{k}" for k in ["csr", "load_use"] + (["divide"] if md else [])]
    bins += [f"irq/withdrawn/carrier_in_{k}" for k in ("ex", "mem", "wb")]
    waits = WAITS if md else WAITS[:-1]
    bins += [f"wait/{w}" for w in waits] + [f"wait/{a}+{b}" for n, a in enumerate(waits) for b in waits[n + 1:]]
    bins += ["flow/suppressed_by_mem", "flow/suppressed_by_wb", "flow/flush_after_redirect", "flow/redirect_after_flush"]
    bins += [f"pair/{a}_{b}/{k}" for a in ("load", "store") for b in ("load", "store") for k in ("ok", "error")]
    if md:
        bins += [f"abort/{a}/{p}/then_{b}" for a in ("mul", "div") for p in ("first", "middle", "last") for b in ("mul", "div")]
    rows = [r for r in range(1, 29) if md or r not in (8, 24, 27)]
    bins += [f"row/H{r}" for r in rows]
    bins += [f"latency/{n}" for n in sim.LATENCY_ROWS if n not in sim.latency_na(config)]
    if c.get("BTB_ENTRIES"):                                            # tb/predict_cover.sv
        bins += [f"predict/{i}/{t}/{k}" for i in BRANCHES for t in ("taken", "not_taken") for k in ("jumped", "went_on")]
        bins += [f"predict/{i}/taken/{k}" for i in ("jal", "jalr") for k in ("jumped", "went_on")]
        bins += [f"predict/{i}/{k}" for i in ("branch", "jal", "jalr") for k in ("right_place", "wrong_place")]
        bins += [f"predict/not_a_transfer/{k}" for k in ("ordinary", "load", "store", "csr", "fence_i", "mret", "exception", "interrupt")]
        bins += ["predict/misaligned_target/jumped", "predict/jumped/behind_a_flush", "predict/undone/flush_next", "predict/undone/then_interrupt",
                 "predict/right/then_interrupt"]
        bins += [f"follow/{k}" for k in ("jumper_is_oldest", "jumper_is_second", "jumper_leaves_at_once", "target_waits", "hit_while_held", "hit_without_room",
                                         "hit_behind_a_jumper", "hit_in_a_redirect", "jumper_dropped", "hit_not_to_follow", "target_failed",
                                         "target_ready", "target_not_there")]
        bins += [f"table/right/{k}" for k in ("weak", "strong", "gone", "replaced")] + ["table/far/jumped", "table/far/went_on"]
        bins += [f"table/enter/{k}" for k in ("empty", "own_weak", "own_strong", "other_weak", "other_strong")]
        bins += [f"table/drop/{k}" for k in ("gone", "weak", "strong")]
    assert len(bins) == len(set(bins))
    return bins


# --- Counts ---------------------------------------------------------------------------------------
KINDS = {"v_line": "line", "v_branch": "branch", "v_expr": "expression", "v_toggle": "toggle"}
IGNORE = re.compile(r"^(rvfi_|csr_trace_|trace_(old|new)_o)")         # the trace port is not design


def read_points(path):
    """(file, line, column, kind, name) -> count, all instances together."""
    points = collections.Counter()
    for line in open(path, errors="replace"):
        m = re.match(r"^C '(.*)' (\d+)$", line)
        if not m:
            continue
        f = dict(x.split("\x02", 1) for x in m.group(1).split("\x01") if "\x02" in x)
        kind = KINDS.get(f.get("page", "").split("/")[0])
        name = f.get("o", "")
        if kind and not IGNORE.match(name) and pathlib.Path(f["f"]).name.startswith("rvp_"):
            points[(pathlib.Path(f["f"]).name, int(f["l"]), int(f.get("n", 0)), kind, name)] += int(m.group(2))
    return points


def merge(config):
    """All counts of a configuration: its rvp_full_top and rvp_core builds."""
    points, bins = collections.Counter(), collections.Counter()
    for device in (config, config + "@core"):
        d = TOP / "counts" / f"verilator_{device}"
        if not d.is_dir():
            continue
        dats = sorted(d.glob("*.dat"))
        groups = [dats[i:i + 100] for i in range(0, len(dats), 100)]

        def one(k):
            out = d / f"merged{k}.cov"
            subprocess.run(["verilator_coverage", "--write", out, *groups[k]], check=True, stdout=subprocess.DEVNULL)
            return read_points(out)
        with cf.ThreadPoolExecutor(sim.JOBS) as pool:
            for p in pool.map(one, range(len(groups))):
                for key, n in p.items():
                    points[key] += n
        for f in d.glob("*.bins"):
            for line in f.read_text().splitlines():
                name, n = line.rsplit(" ", 1)
                bins[name] += int(n)
    return points, bins


def explanations(config):
    """Rows of docs/coverage_holes.tsv: configurations, kind (bin or code), pattern, class, reason."""
    rows = []
    path = REPO / "docs/coverage_holes.tsv"
    if path.exists():
        for line in path.read_text(encoding="utf-8").splitlines()[1:]:
            configs, kind, pattern, cls, reason = line.split("\t")
            if configs == "all" or config in configs.split(","):
                rows.append((kind, re.compile(pattern), cls, reason))
    return rows


def report(config, args, header):
    points, bins = merge(config)
    planned = plan(config)
    rows = explanations(config)
    lines, bad = [], 0
    source = {f.name: f.read_text(encoding="utf-8").splitlines() for f in (REPO / "rtl").glob("*.sv")}

    unknown = sorted(set(bins) - set(planned))
    for b in unknown:
        print(f"{config}: bin without a plan: {b} ({bins[b]})")
        bad += 1
    holes = [("bin", b) for b in planned if not bins[b]]
    for (file, line, col, kind, name), n in sorted(points.items()):
        if n == 0:
            holes.append(("code", f"{file}:{line}:{col} {kind} {name} | {source[file][line - 1].strip()}"))
    used, why = collections.Counter(), collections.Counter()
    for kind, text in holes:
        hits = [i for i, r in enumerate(rows) if r[0] == kind and r[1].search(text)]
        if not hits:
            print(f"{config}: unexplained {kind} hole: {text}")
            bad += 1
            continue
        used[hits[0]] += 1
        why[(kind, rows[hits[0]][2])] += 1
    for i, r in enumerate(rows):
        if not used[i]:
            print(f"{config}: this explanation has no hole: {r[0]} {r[1].pattern}")
            bad += 1

    lines.append(f"functional bins: {len(planned)} planned, {len(planned) - sum(k == 'bin' for k, _ in holes)} hit, "
                 f"{sum(k == 'bin' for k, _ in holes)} not hit")
    lines.append(f"{'file':20s}" + "".join(f"{k:>20s}" for k in KINDS.values()))
    table = collections.defaultdict(lambda: [0, 0])
    for (file, _, _, kind, _), n in points.items():
        for f in (file, "total"):
            table[(f, kind)][0] += n > 0
            table[(f, kind)][1] += 1
    for file in sorted({p[0] for p in points}) + ["total"]:
        cells = [table[(file, k)] for k in KINDS.values()]
        lines.append(f"{file:20s}" + "".join(f"{f'{a} / {b}' if b else '-':>20s}" for a, b in cells))
    for (kind, cls), n in sorted(why.items()):
        lines.append(f"{kind} holes, {cls}: {n}")
    text = "\n".join(lines) + "\n"
    print(f"--- {config}\n{text}", end="", flush=True)
    if args.save:
        f = REPO / f"results/coverage/{config}.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(header + text + "\nCounts of the functional bins\n" + "".join(f"{b:44s} {bins[b]}\n" for b in planned))
    return bad


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--configs", nargs="*", default=[*sim.MAIN, "btb"])
    ap.add_argument("--seeds", default="1:41")
    ap.add_argument("--save", action="store_true")
    ap.add_argument("--report-only", action="store_true", help="use the counts of the last run")
    args = ap.parse_args()
    bad = 0
    if not args.report_only:
        shutil.rmtree(TOP / "counts", ignore_errors=True)
        ns = argparse.Namespace(names=[], configs=args.configs, seeds=args.seeds)
        bad += sim.directed(ns)
        ns.configs = [c + d for c in args.configs for d in ("", "@core")]
        bad += sim.random_suite(ns)
        if "full" in args.configs:
            ns.configs = ["full"]
            bad += sim.rvtests(ns)
    header = (f"# Written by scripts/coverage.py: directed tests in all memory modes, random seeds {args.seeds}, riscv-tests (FULL).\n"
              f"# git tree of rtl/: {provenance.rtl_tree()}\n")
    for c in args.configs:
        bad += report(c, args, header)
    print(f"coverage: {bad} problems")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
