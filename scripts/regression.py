#!/usr/bin/env python3
"""Runs every simulation suite and keeps one summary (docs/verification.md).

  regression.py [--save] [SUITE...]

The suites are the commands below, each with its own checks and its own exit status; this script
only runs them one after the other and collects the lines that say how many runs there were and how
many failed. --save writes them to results/sim/summary.txt and needs every suite. Run through
scripts/regression.sh.
"""
import argparse
import os
import pathlib
import re
import subprocess
import sys
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
LOGS = pathlib.Path(os.environ["RVP_WORK"]) / "regression"
SEEDS = "1:201"
SUITES = {
    "lint": ["lint.sh"],
    "unit": ["unit.sh"],
    "directed": ["sim.sh", "directed"],
    "random": ["sim.sh", "random", "--seeds", SEEDS],
    # The legal parameter values outside the three configurations (spec section 8.2, parameter sweep).
    "sweep-random": ["sim.sh", "random", "--configs", "full_i", "full_d1", "full_d2", "full_rst", "tiny1_nrst", "tiny2_m", "--seeds", "1:21"],
    "rvtests": ["sim.sh", "rvtests"],
    # The core with a branch target buffer (docs/predictor.md). "directed" and "compiled" have it too.
    "btb-random": ["sim.sh", "random", "--configs", "btb", "btb@core", "btb4", "btbx", "btbx@core", "--seeds", SEEDS],
    "btb-rvtests": ["sim.sh", "rvtests", "--configs", "btb", "btbx"],
    "btb-xsim": ["sim.sh", "xsim", "--configs", "btb"],
    "btb-pins": ["sim.sh", "pins", "--configs", "btb"],
    "btb-midreset": ["sim.sh", "midreset", "--configs", "btb"],
    "act4-full": ["act4.sh", "full"],
    "act4-tiny": ["act4.sh", "tiny"],
    "compiled": ["bench.sh", "lockstep"],
    "inject": ["sim.sh", "inject"],
    "xsim": ["sim.sh", "xsim"],
    "pins": ["sim.sh", "pins"],
    "midreset": ["sim.sh", "midreset"],
    "system": ["sim.sh", "system"],
    "system-random": ["sim.sh", "random", "--configs", "sys1", "sys2", "--seeds", "1:31"],
}
RESULT = re.compile(r"^(?!FAIL).*\b\d+ (?:other )?(?:failed|failures)\b.*|^(?:directed|random): .*(?:checked|seeds).*|^(?:lint|unit|inject): .*", re.M)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("suites", nargs="*", default=[], metavar="SUITE", help=", ".join(SUITES))
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    names = args.suites or list(SUITES)
    if set(names) - set(SUITES):
        raise SystemExit(f"regression.py: no such suite: {', '.join(sorted(set(names) - set(SUITES)))}")
    if args.save and args.suites:
        raise SystemExit("regression.py: --save needs every suite")
    head = provenance.rtl_tree()
    LOGS.mkdir(parents=True, exist_ok=True)
    text, failed = [], []
    for name in names:
        script, *options = SUITES[name]
        start = time.time()
        r = subprocess.run(["bash", REPO / "scripts" / script, *options], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        (LOGS / f"{name}.log").write_text(r.stdout + r.stderr)
        lines = [m.group(0) for m in RESULT.finditer(r.stdout)] or ["no result line"]
        if r.returncode or lines == ["no result line"]:
            failed.append(name)
            lines.append(f"FAILED, exit status {r.returncode}, see {LOGS / name}.log")
        text += [f"{name}: {' '.join(map(str, SUITES[name]))}"] + [f"  {x}" for x in lines]
        print("\n".join(text[-len(lines) - 1:]) + f"\n  [{time.time() - start:.0f} s]", flush=True)
    text.append(f"{len(names)} suites, {len(failed)} failed" + (": " + ", ".join(failed) if failed else ""))
    print(text[-1])
    if args.save and not failed:
        out = REPO / "results/sim/summary.txt"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text("# Written by scripts/regression.py: every simulation suite and its own result lines.\n"
                       f"# git tree of rtl/: {head}\n" + "\n".join(text) + "\n", newline="\n")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
