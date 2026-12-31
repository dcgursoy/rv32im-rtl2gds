#!/usr/bin/env python3
"""Seeded faults against each layer of the verification on its own (docs/spec.md section 8.8).

  faults.py [--layers directed random rvfi] [--only FAULT...] [--save | --part FILE]
  faults.py --join FILE...

Every fault is one small change in a copy of the RTL, taken from the hazard table. On the FULL
configuration, or with a branch target buffer in it if the fault is one of the predictor (btb_*,
docs/predictor.md), each copy goes through

  directed   the directed tests in every memory mode, under Verilator
  random     the fixed-seed random programs, seed by seed from 1, until one fails
  rvfi       every riscv-formal check of the configuration

The project's own properties see the same faults in props.py --mutants, whose result file is
quoted in the last column. The question is which layer notices what, so nothing here has to be
found by every layer; the exit status is non-zero if a fault is found by none of them. `none` and
`btb_none` are the RTL as it is: there every layer has to stay silent. --save writes
results/faults.txt. A run of every fault takes many hours; --part writes what one run found to a file,
and --join makes results/faults.txt out of such files, if they cover every fault exactly once and all
belong to the RTL in rtl/. Run through scripts/faults.sh.
"""
import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

import provenance
from props import MUTANTS

REPO = pathlib.Path(os.environ["RVP_REPO"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "faults"
# Fault -> rows of the hazard table (section 5.10) it breaks
FAULTS = {
    "none": "control, the RTL without a fault",
    "fwd_priority": "H3", "no_wb_bypass": "H4", "no_load_use": "H5", "no_capture": "H6", "wrong_head_pc": "H7",
    "md_operand": "H1, H2 for mul/div", "s1_error": "H11, H12", "s1_older_flush": "H12", "csr_no_hold": "H13, H17",
    "csr_hold_short": "H13, H17", "fence_i_plain": "H14", "trap_mpie": "H15", "irq_mepc": "H16", "irq_executes": "H16",
    "irq_cause_late": "H16", "redirect_wrong": "H21", "redirect_twice": "H22", "keep_discarded": "H25, H26",
    "inst_on_trap": "section 3.2",
    # The branch predictor. With the last thirteen every instruction still does the right thing: only time is lost.
    "btb_none": "control, the RTL without a fault, with a branch target buffer",
    **{f"btb_{n}": "predictor.md section 4" for n in ("no_undo", "any_target", "undo_where", "jalr_guess", "low_bits")},
    **{f"btb_{n}": "predictor.md section 3" for n in ("two_jumps", "jump_lost", "jump_early", "jump_stays", "follow_old", "held_moves", "flag_lost", "disc_count")},
    "btb_undo_right": "predictor.md section 4", "btb_idle": "predictor.md section 3", "btb_after_wait": "predictor.md section 3",
    "btb_flag_early": "predictor.md section 3", "btb_late_target": "section 5.3, redirect rule 3",
    **{f"btb_{n}": "predictor.md section 2" for n in ("wr_always", "wr_dropped", "wr_where", "wr_right", "tag", "far", "strong", "kept")},
}
CONTROLS = ("none", "btb_none")
RANDOM_SEEDS, BATCH = 200, 10
MAX_CYCLES = 1_000_000                # the longest directed run on FULL takes 764,205
KINDS = [("lockstep", r"LOCKSTEP MISMATCH"), ("assertion", r"Assertion failed"), ("bus checker", r"TB ERROR|scoreboard|bus_checker"),
         ("latency", r"irq_latency:"), ("cycle cost", r"TB cycle cost"), ("program", r"TB program reported"), ("timeout", r"TB FAIL timeout|TIMEOUT")]


def script(name, args, env, log):
    """Runs one of the other scripts of this directory; returns its output."""
    r = subprocess.run(["bash", REPO / "scripts" / name, *args], env={**os.environ, **env}, capture_output=True, text=True)
    log.write_text(r.stdout + r.stderr)
    return r.stdout


def noticed_by(out):
    """Which mechanism reported the failures: from the logs the runner names."""
    kinds = {}
    for log in re.findall(r"^     log: (\S+)", out, re.M):
        text = pathlib.Path(log).read_text(errors="replace") if pathlib.Path(log).exists() else ""
        for kind, pattern in KINDS:
            if re.search(pattern, text):
                kinds[kind] = kinds.get(kind, 0) + 1
                break
        else:
            kinds["other"] = kinds.get("other", 0) + 1
    return ", ".join(f"{k} {n}" for k, n in sorted(kinds.items(), key=lambda t: -t[1]))


def judged(rows, out, note):
    """A run that ended without a message of any checker, one that ran out of memory for example, finds nothing."""
    by = noticed_by(out)
    if not rows and re.fullmatch(r"(other \d+)?", by):
        return False, f"no result, runs ended without a message ({by})"
    return True, f"{note} ({by})"


def directed(env, d, config):
    out = script("sim.sh", ["directed", "--configs", config], env, d / "directed.txt")
    m = re.search(r"directed: (\d+) runs, (\d+) failed", out)
    tests = {x.split("/")[1] for x in re.findall(r"^FAIL (\S+):", out, re.M)}
    if not m:
        return False, "no result"
    rows = len(re.findall(r"^(ROW|LATENCY) ", out, re.M))
    if int(m.group(2)) == 0 and rows == 0:
        return False, "not found"
    return judged(rows, out, f"{m.group(2)} of {m.group(1)} runs, {len(tests)} tests")


def random_programs(env, d, config):
    for first in range(1, RANDOM_SEEDS + 1, BATCH):
        out = script("sim.sh", ["random", "--seeds", f"{first}:{first + BATCH}", "--configs", config, f"{config}@core"], env, d / "random.txt")
        m = re.search(r"random: (\d+) runs, (\d+) failed", out)
        if not m:
            return False, "no result"
        if int(m.group(2)):
            seeds = {int(s) for s in re.findall(r"^FAIL \S+/seed(\d+):", out, re.M)}
            return judged(0, out, f"seed {min(seeds)}; {len(seeds)} of the {BATCH} seeds from {first}")
    return False, f"not found in {RANDOM_SEEDS} seeds"


def rvfi(env, d, config):
    out = script("rvfi.sh", ["--configs", config], env, d / "rvfi.txt")
    m = re.search(rf"rvfi {config}: (\d+) checks, (\d+) pass", out)
    if not m:
        return False, "no result"
    failed = [n.removesuffix("_ch0") for n in re.findall(rf"^FAIL +{config}/(\S+) at", out, re.M)]
    others = int(m.group(1)) - int(m.group(2)) - len(failed)
    return bool(failed), (", ".join(sorted(failed)) if failed else f"not found by {m.group(1)} checks") + (f"; {others} inconclusive" if others else "")


LAYERS = {"directed": directed, "random": random_programs, "rvfi": rvfi}


def save(blocks):
    (REPO / "results/faults.txt").write_text(
        "# Written by scripts/faults.py. One fault at a time in a copy of the RTL, FULL configuration (btb_*: with a\n"
        f"# branch target buffer of 16 entries); each layer on its own. What the faults are: MUTANTS in scripts/props.py. Random programs: seeds 1 to {RANDOM_SEEDS}, stopped\n"
        f"# after the first {BATCH} seeds with a failure. rvfi: every riscv-formal check of FULL.\n"
        f"# git tree of rtl/: {provenance.rtl_tree()}\n" + "\n".join(blocks) + "\n")


def properties():
    """{fault: the property that found it and the step} from the result file of props.py --mutants."""
    f = REPO / "results/formal/props_mutants.txt"
    return dict(re.findall(r"^  (\w+) +\w+ +FAIL +(.*)$", f.read_text(), re.M)) if f.exists() else {}


def own_row(name, own):
    return f"    {'properties':10s} {'found' if name in own else 'not run':10s} {own.get(name, '')}"


def join(files):
    """Puts the parts together. The verdicts are read again from the text; what the properties say is
    taken from their result file as it is now, which has to belong to the same RTL."""
    found, own = {}, properties()
    head = re.search(r"^# git tree of rtl/: (\w+)", (REPO / "results/formal/props_mutants.txt").read_text(), re.M).group(1)
    if head != provenance.rtl_tree():
        raise SystemExit(f"faults.py: results/formal/props_mutants.txt belongs to rtl {head}, not to the RTL in rtl/")
    for f in files:
        head, body = f.read_text().split("\n", 1)
        if head != f"rtl {provenance.rtl_tree()}":
            raise SystemExit(f"faults.py: {f} belongs to {head}, not to the RTL in rtl/")
        name = body.split(":", 1)[0]
        if name not in FAULTS or name in found or len(re.findall(r"^    (?:directed|random|rvfi) ", body, re.M)) != len(LAYERS):
            raise SystemExit(f"faults.py: {f} is not one complete result, or the second for its fault")
        found[name] = "\n".join([x for x in body.rstrip("\n").split("\n") if not x.startswith("    properties")]
                                + ([own_row(name, own)] if name not in CONTROLS else []))
    if set(found) != set(FAULTS):
        raise SystemExit(f"faults.py: no result for {', '.join(sorted(set(FAULTS) - set(found)))}")
    hits = {n: len(re.findall(r"^    \w+ +found ", b, re.M)) for n, b in found.items()}
    if any(hits[n] or re.search("no result|inconclusive", found[n]) for n in CONTROLS):
        raise SystemExit("faults.py: the RTL without a fault raised an alarm")
    save([found[n] for n in FAULTS])
    missed = [n for n, h in hits.items() if n not in CONTROLS and not h]
    print(f"faults: {len(FAULTS) - len(CONTROLS)} faults, {len(missed)} found by no layer {' '.join(missed)}")
    return 1 if missed else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--layers", nargs="*", default=list(LAYERS), choices=list(LAYERS))
    ap.add_argument("--only", nargs="*", default=list(FAULTS), choices=list(FAULTS))
    ap.add_argument("--save", action="store_true")
    ap.add_argument("--part", type=pathlib.Path)
    ap.add_argument("--join", nargs="+", type=pathlib.Path)
    args = ap.parse_args()
    if args.join:
        return join(args.join)
    if args.part and (len(args.only) != 1 or len(args.layers) < len(LAYERS)):
        raise SystemExit("faults.py: --part is for one fault and every layer")
    if args.save and (len(args.only) < len(FAULTS) or len(args.layers) < len(LAYERS)):
        raise SystemExit("faults.py: --save needs every fault and every layer")
    text, missed, false_alarms = [], 0, 0
    own = properties()
    for name in args.only:
        d = WORK / name
        shutil.rmtree(d, ignore_errors=True)
        shutil.copytree(REPO / "rtl", d / "rtl")
        if name not in CONTROLS:
            module, old, new, _ = MUTANTS[name]
            f = d / "rtl" / f"{module}.sv"
            code = f.read_text(encoding="utf-8")
            if code.count(old) != 1:
                raise SystemExit(f"faults.py: {name}: the text to replace occurs {code.count(old)} times")
            f.write_text(code.replace(old, new), encoding="utf-8")
        env = {"RVP_RTL_DIR": str(d / "rtl"), "RVP_WORK": str(d), "RVP_FAULT_CYCLES": str(MAX_CYCLES)}
        rows, found, config = [], 0, "btb" if name.startswith("btb_") else "full"
        for layer in args.layers:
            t = time.time()
            hit, note = LAYERS[layer](env, d, config)
            found += hit
            rows.append(f"    {layer:10s} {'found' if hit else 'NOT FOUND':10s} {note}  [{time.time() - t:.0f} s]")
        if name in CONTROLS:
            false_alarms += found + sum("no result" in x or "inconclusive" in x for x in rows)
        else:
            rows.append(own_row(name, own))
            missed += not found and name not in own
        block = "\n".join([f"{name}: {FAULTS[name]}", *rows])
        print(block, flush=True)
        text.append(block)
        if args.part:
            args.part.write_text(f"rtl {provenance.rtl_tree()}\n{block}\n")
        for x in ("sim", "rvfi"):                      # the logs of the summary stay
            shutil.rmtree(d / x, ignore_errors=True)
    if args.save and not false_alarms:
        save(text)
    print(f"faults: {len(set(args.only) - set(CONTROLS))} faults, {missed} found by no layer; {false_alarms} alarms without a fault")
    return 1 if missed or false_alarms else 0


if __name__ == "__main__":
    sys.exit(main())
