#!/usr/bin/env python3
"""Proves rvp_muldiv equal to the operators *, / and % at reduced width (docs/formal.md).

  muldiv_eq.py [--save] [--jobs N] [CASE...]     a case is WIDTHxSTEP, for example 8x4

Each case is proven in SBY's prove mode, by induction with a k longer than the operation takes
or by property-directed reachability: one run for
the four divide operations and one for each multiply operation. The reference it is proven equal
to is formal/muldiv/muldiv_ref.sv; the runs named "ref" compare that with the operators for all
2^16 operand pairs of each of the eight operations, by simulation. The runs named "hs" prove the
handshake alone, at 32 bits, for every MUL_STEP. --save writes results/formal/muldiv.txt.
Run it through scripts/muldiv_eq.sh.
"""
import argparse
import concurrent.futures as cf
import os
import pathlib
import shutil
import subprocess
import sys
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
ROOT = pathlib.Path(os.environ["RVP_WORK"]) / "muldiv_eq"
OPS = {"div": "-DEQ_DIV", "mul": "-DEQ_OP=0", "mulh": "-DEQ_OP=1", "mulhsu": "-DEQ_OP=2", "mulhu": "-DEQ_OP=3"}
CASES = ["8x1", "8x2", "8x4", "8x8"]
HANDSHAKE = [f"32x{s}" for s in (1, 2, 4, 8, 16, 32)]
TIMEOUT = 5400                                # seconds; the slowest proof needs one minute on an idle machine
STATEMENTS = {"eq": 9, "hs": 9, "ref": 1}    # assertions in the elaborated design, 4 of them in the unit


# Faults put into a copy of the unit, at 8x4; a bounded search has to end with a counterexample.
FAULTS = {
    "unsigned_digit":  ("mulh", "last && b_signed && lo_q[MUL_STEP-1]);", "1'b0);"),
    "sum_unsigned":    ("mulhsu", "{!hi[MD_WIDTH], hi[MD_WIDTH-1:0]}",
                        "{1'b1, hi[MD_WIDTH-1:0]}"),
    "zero_divisor":    ("div", "(neg_a != neg_b) && (opb_q[MD_WIDTH-1:0] != '0)", "(neg_a != neg_b)"),
    "remainder_sign":  ("div", "neg_rem_d = neg_a;", "neg_rem_d = neg_a != neg_b;"),
    "no_abort":        ("mul", "if (flush_i) state_d = ST_IDLE;", ""),
}


def engine(case, op, mode):
    """The high half of a product formed in one step is out of reach for the word-level solver;
    ABC's property-directed reachability, which is an unbounded proof as well, closes it."""
    width, step = case.split("x")
    return "abc pdr" if mode == "prove" and op.startswith("mulh") and width == step else "smtbmc boolector"


def steps(case, op, mode):
    """k of the induction, or the depth of a cover or fault run (two operations after each other)."""
    width, step = map(int, case.split("x"))
    if op == "hs":
        return 3
    if mode in ("cover", "bmc"):
        return 2 * width + 12
    return width + 4 if op == "div" else width // step + 3


def run(case, op, mode, fault=None):
    width, step = map(int, case.split("x"))
    top = "muldiv_hs" if op == "hs" else "muldiv_eq"
    d = ROOT / f"{case}-{fault or op}-{mode}"
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    files = [REPO / "rtl/rvp_muldiv.sv", REPO / f"formal/muldiv/{top}.sv"]
    if op != "hs":
        files.append(REPO / "formal/muldiv/muldiv_ref.sv")
    for f in files:
        shutil.copy(f, d)
    if fault:
        _, old, new = FAULTS[fault]
        text = (d / "rvp_muldiv.sv").read_text()
        if text.count(old) != 1:
            raise SystemExit(f"muldiv_eq.py: fault {fault}: the text to replace occurs {text.count(old)} times")
        (d / "rvp_muldiv.sv").write_text(text.replace(old, new))
    (d / "eq.sby").write_text(
        f"[options]\nmode {mode}\n"
        + (f"depth {steps(case, op, mode)}\n" if engine(case, op, mode) != "abc pdr" else "")
        + f"\n[engines]\n{engine(case, op, mode)}\n\n[script]\n"
        f"read_verilog -formal -sv -DRVP_ASSERT {OPS.get(op, '')} "
        + " ".join(f.name for f in files)
        + "\nchparam " + (f"-set MD_WIDTH {width} " if op != "hs" else "") + f"-set MUL_STEP {step} {top}\n"
        f"prep -flatten -nordff -top {top}\ncheck -assert\n"
        "tee -o count.txt select -count t:$check r:FLAVOR=assert %i\n\n[files]\n"
        + "\n".join(f.name for f in files) + "\n")
    t = time.time()
    try:
        subprocess.run(["sby", "-f", "eq.sby"], cwd=d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       stdin=subprocess.DEVNULL, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        pass
    marker = [m for m in ("PASS", "FAIL", "UNKNOWN", "TIMEOUT", "ERROR") if (d / "eq" / m).exists()]
    found = [f for f in (d / "eq").rglob("count.txt")]
    n = int(found[0].read_text().split()[0]) if found else 0
    return case, op, mode, marker[0] if len(marker) == 1 else "NO RESULT", n, time.time() - t


def reference(case):
    """All operand pairs of all operations: muldiv_ref.sv against the operators."""
    width, step = map(int, case.split("x"))
    d, t = ROOT / f"{case}-ref", time.time()
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    src = REPO / "formal/muldiv"
    log = subprocess.run(["iverilog", "-g2012", f"-Pmuldiv_ref_tb.W={width}", f"-Pmuldiv_ref_tb.MUL_STEP={step}",
                          "-s", "muldiv_ref_tb", "-o", d / "sim", src / "muldiv_ref.sv", src / "muldiv_ref_tb.sv"],
                         capture_output=True, text=True)
    text = log.stdout + log.stderr
    if log.returncode == 0:
        text += subprocess.run(["vvp", "-n", d / "sim"], capture_output=True, text=True, timeout=TIMEOUT).stdout
    (d / "log.txt").write_text(text)
    good = f"REFERENCE {8 << 2 * width} operand pairs and operations, 0 wrong" in text
    return case, "ref", "all", "PASS" if good else "FAIL", STATEMENTS["ref"], time.time() - t


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cases", nargs="*", default=CASES)
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS", "4")))
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    jobs = [(c, "hs", "prove") for c in HANDSHAKE] if args.cases == CASES else []
    jobs += [(c, "ref", "all") for c in args.cases] + [(c, "div", "cover") for c in args.cases]
    jobs += [(c, o, "prove") for c in args.cases for o in OPS]
    head = provenance.rtl_tree()
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        results = list(pool.map(lambda j: reference(j[0]) if j[1] == "ref" else run(*j), jobs))
        seeded = FAULTS if args.cases == CASES else {}
        faults = list(pool.map(lambda f: (f, run("8x4", FAULTS[f][0], "bmc", f)[3]), seeded))
    lines = [f"{'width x step':14s} {'op':6s} {'mode':6s} {'k':>3s} {'assertions':>10s}  result     seconds"]
    for case, op, mode, verdict, n, seconds in results:
        k = "-" if op == "ref" else "pdr" if engine(case, op, mode) == "abc pdr" else steps(case, op, mode)
        lines.append(f"{case:14s} {op:6s} {mode:6s} {k:>3} {n:10d}  {verdict:9s} {seconds:8.0f}")
    for fault, verdict in faults:
        lines.append(f"{'fault':14s} {FAULTS[fault][0]:6s} {fault:20s}  {verdict} (FAIL is required)")
    bad = sum(verdict != "FAIL" for _, verdict in faults)
    bad += sum(1 for r in results if r[3] != "PASS" or r[4] != STATEMENTS.get(r[1], STATEMENTS["eq"]))
    lines.append(f"{len(results) + len(faults)} runs, {bad} not as required")
    text = "\n".join(lines) + "\n"
    print(text, end="")
    if args.save:
        f = REPO / "results/formal/muldiv.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("# Written by scripts/muldiv_eq.py. rvp_muldiv against *, / and % (docs/formal.md).\n"
                     "# mode prove: a PASS holds at any depth, for that width and step. k is the depth of the\n"
                     "# induction, or pdr for ABC's property-directed reachability.\n"
                     f"# git tree of rtl/: {head}\n" + text)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
