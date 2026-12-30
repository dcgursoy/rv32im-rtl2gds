#!/usr/bin/env python3
"""riscv-formal checks of rvp_core (docs/spec.md section 8.4).

  rvfi.py [--configs full tiny1 ...] [--only REGEX] [--jobs N] [--save]

Generates the checks from formal/rvfi/<config>.cfg with riscv-formal's own genchecks.py, runs
every one with SBY and reads the verdict from the marker file each run leaves behind. Only a
PASS marker counts; FAIL, UNKNOWN, TIMEOUT, ERROR and a missing marker are failures. The configuration
btb is full.cfg with a branch target buffer (docs/predictor.md); formal/props/btb_oracle.sv, whose answers are
free, stands in for the buffer, so the result holds for every size and any content. With
--save the table goes to results/formal/rvfi_<config>.txt. Run it through scripts/rvfi.sh.

Every result is bounded: "no counterexample at depth N", for each check at its own N.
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
RTL_DIR = pathlib.Path(os.environ.get("RVP_RTL_DIR") or REPO / "rtl")       # a faulty copy, see faults.py
RF = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-formal"
ROOT = pathlib.Path(os.environ["RVP_WORK"]) / "rvfi"
CONFIGS = ["full", "tiny1", "tiny2", "btb"]
BTB = "`define RVP_FORMAL_DEPTH 3\n"        # the line of full.cfg behind which the define for "btb" goes
TIMEOUT = 4 * 3600                    # per check (spec 8.4)
# Yosys only warns when a name is not declared or has no driver; in this project both are bugs.
BAD_WARNING = re.compile(r"implicitly declared|has no driver|used but has no driver|Driver-driver conflict")


def generate(config):
    """The layout genchecks.py insists on, with copies of the sources (it cannot take a space
    in a path), and a fresh set of checks."""
    core = ROOT / config / "cores" / "rvp"
    shutil.rmtree(ROOT / config, ignore_errors=True)
    (core / "src").mkdir(parents=True)
    (ROOT / config / "insns").symlink_to(RF / "insns")
    shutil.copytree(RF / "checks", ROOT / config / "checks")
    # rvfi_fault_check.sv at the pinned commit does not parse unless mcause is on the trace port:
    # an empty else branch stands one line below the `endif it belongs in front of. The two
    # lines are swapped in the copy; with mcause traced the text means the same as before.
    fault = ROOT / config / "checks/rvfi_fault_check.sv"
    text, wrong, right = fault.read_text(), "`endif\n\t\t\t\telse begin end\n", "\t\t\t\telse begin end\n`endif\n"
    if text.count(wrong) != 1:
        raise SystemExit("rvfi.py: rvfi_fault_check.sv is not the file this correction was written for")
    fault.write_text(text.replace(wrong, right))
    for f in [*RTL_DIR.glob("*.sv"), REPO / "tb/bus_checker.sv", REPO / "formal/rvfi/wrapper.sv"]:
        shutil.copy(f, core / "src" / f.name)
    cfg = (REPO / "formal/rvfi" / f"{'full' if config == 'btb' else config}.cfg").read_text()
    if config == "btb":
        assert cfg.count(BTB) == 1
        cfg = cfg.replace(BTB, BTB + "`define RVP_FORMAL_BTB 16\n")
        shutil.copy(REPO / "formal/props/btb_oracle.sv", core / "src/rvp_btb.sv")
    (core / f"{config}.cfg").write_text(cfg)
    r = subprocess.run([sys.executable, "../../checks/genchecks.py", config], cwd=core, capture_output=True, text=True)
    (core / "genchecks.log").write_text(r.stdout + r.stderr)
    if r.returncode or "not supported" in r.stdout:
        raise SystemExit(f"rvfi.py: genchecks failed, see {core}/genchecks.log")
    return core / config


def check_assumptions(config, sby):
    """Section 8.8: an assumption is where it belongs and nowhere else (table in docs/formal.md).
    The bound on memory delays (RISCV_FORMAL_FAIRNESS) belongs to liveness and hang, the
    assumption on x0 to x15 to the insn and CSR checks of TINY, and the declaration of every address as
    I/O to the bus_dmem_io checks."""
    text, name = sby.read_text(), sby.stem
    block = re.search(r"^\[file assume_stmts\.vh\]\n(.*?)(?=^\[|\Z)", text, re.M | re.S)
    have = {"fairness": "RISCV_FORMAL_FAIRNESS" in text,
            "x0-x15": bool(block and block.group(1).strip()),
            "all I/O": "RISCV_FORMAL_IOADDR" in text}
    marker = "e_csr" if name.startswith("csrc_any") else "e_reads_rs1"
    want = {"fairness": name.startswith(("liveness", "hang")),
            "x0-x15": config.startswith("tiny") and name.startswith(("insn_", "csrw_", "csrc_any")),
            "all I/O": name.startswith("bus_dmem_io_")}
    if have != want or (have["x0-x15"] and marker not in block.group(1)):
        raise SystemExit(f"rvfi.py: {config}/{name}: assumptions are {have}, expected {want}")


def depth_of(sby):
    """The cycle at which the check looks, from the generated file."""
    text = sby.read_text()
    m = re.search(r"RISCV_FORMAL_CHECK_CYCLE (\d+)", text) or re.search(r"^depth (\d+)", text, re.M)
    n = int(m.group(1))
    if n > 255:                       # the framework's cycle counter saturates: vacuous pass
        raise SystemExit(f"rvfi.py: {sby.name}: depth {n} is above 255 and would check nothing")
    return n


def run_check(sby):
    t = time.time()
    try:
        subprocess.run(["sby", "-f", sby.name], cwd=sby.parent, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       stdin=subprocess.DEVNULL, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        pass
    work = sby.with_suffix("")
    marker = [m for m in ("PASS", "FAIL", "UNKNOWN", "TIMEOUT", "ERROR") if (work / m).exists()]
    verdict = marker[0] if len(marker) == 1 else "NO MARKER"
    log = work / "model/design.log"
    if verdict == "PASS" and (not log.exists() or BAD_WARNING.search(log.read_text())):
        verdict = "BAD WARNING"
    return sby.stem, depth_of(sby), verdict, time.time() - t


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--configs", nargs="*", default=CONFIGS)
    ap.add_argument("--only", default="", help="regular expression, matched at the start of the check name")
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS", "5")))
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    if args.save and (args.only or RTL_DIR != REPO / "rtl"):
        raise SystemExit("rvfi.py: --save needs the complete set of checks and the RTL itself")

    head = provenance.rtl_tree()
    checks = [(c, sby) for c in args.configs for sby in sorted(generate(c).glob("*.sby")) if re.match(args.only, sby.stem)]
    for c, sby in checks:
        check_assumptions(c, sby)
    start, results = time.time(), {c: [] for c in args.configs}
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        futures = {pool.submit(run_check, sby): (c, sby) for c, sby in checks}
        for f in cf.as_completed(futures):
            c, sby = futures[f]
            results[c].append(f.result())
            name, depth, verdict, secs = f.result()
            if verdict != "PASS":
                print(f"{verdict:8s} {c}/{name} at depth {depth}: {sby.with_suffix('')}/logfile.txt", flush=True)
    failed = 0
    for c in args.configs:
        rows = sorted(results[c])
        bad = [r for r in rows if r[2] != "PASS"]
        failed += len(bad)
        slow = max(rows, key=lambda r: r[3], default=("", 0, "", 0))
        print(f"rvfi {c}: {len(rows)} checks, {len(rows) - len(bad)} pass; slowest {slow[0]} {slow[3]:.0f} s")
        if args.save:
            out = REPO / "results/formal" / f"rvfi_{c}.txt"
            out.parent.mkdir(parents=True, exist_ok=True)
            commit = subprocess.run(["git", "-C", RF, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
            with open(out, "w") as f:
                f.write(f"# riscv-formal checks of rvp_core, configuration {c} (formal/rvfi/{'full.cfg with a free target buffer, scripts/rvfi.py' if c == 'btb' else c + '.cfg'})\n"
                        f"# riscv-formal commit {commit}\n"
                        f"# git tree of rtl/: {head}\n"
                        "# PASS means: no counterexample at exactly the cycle given as depth, counted from reset.\n"
                        "# These are bounded checks, not proofs.\n"
                        f"# {'check':24s} {'depth':>5s}  {'result':8s} {'seconds':>8s}\n")
                for name, depth, verdict, secs in rows:
                    f.write(f"  {name:24s} {depth:5d}  {verdict:8s} {secs:8.0f}\n")
                f.write(f"# {len(rows)} checks, {len(rows) - len(bad)} pass\n")
    print(f"rvfi: {time.time() - start:.0f} s")
    return 1 if failed or not checks else 0


if __name__ == "__main__":
    sys.exit(main())
