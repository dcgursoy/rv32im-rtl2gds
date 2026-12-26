#!/usr/bin/env python3
"""Checks of the TINY layout beyond the shuttle's own (docs/spec.md section 9.2).

  tt_signoff.py [--save] [NAME]     NAME: a project that scripts/tt.sh has built, default rv32e

The shuttle's build stops on setup, hold, routing, LVS and Magic DRC errors. Its template leaves out
the comparison of the two GDS writers and the full KLayout rule deck, and it does not stop on slew,
capacitance or antenna violations. This script

  - runs KLayout's XOR, rule deck and antenna deck on the layout the build made;
  - reads every count that "signoff clean" needs (section 9.1), at the three corners of the PDK;
  - looks at the final netlist: every flop has a reset, and no latch exists.

Anything that is not zero or is missing is listed, and the exit status is 0 only if the list is empty.
--save writes results/tiny/NAME_signoff.txt. Run through scripts/tt_signoff.sh.
"""
import argparse
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "tt"
CORNERS = ["nom_fast_1p32V_m40C", "nom_typ_1p20V_25C", "nom_slow_1p08V_125C"]
EXTRA = ["KLayout.XOR", "KLayout.DRC", "KLayout.Antenna"]
# Inputs of the template that this design has no use for: the enable, and the input side of the four pins
# that are always outputs (three chip selects and the clock of the serial memories).
UNUSED = {"ena", "uio_in[0]", "uio_in[3]", "uio_in[6]", "uio_in[7]"}


def steps(run):
    return sorted((p for p in run.glob("[0-9]*-*") if (p / "state_out.json").exists()), key=lambda p: int(p.name.split("-")[0]))


def extra_checks(d):
    """The three KLayout steps as a flow of their own, on the last state of the build."""
    config = json.loads((d / "src/config_merged.json").read_text())
    config["meta"] = {"version": 2, "flow": EXTRA}
    if isinstance(config.get("DIE_AREA"), str):        # the template writes it as a string; a flow of its own wants a list
        config["DIE_AREA"] = [float(v) for v in config["DIE_AREA"].split()]
    config.update(RUN_KLAYOUT_XOR=1, RUN_KLAYOUT_DRC=1)
    (d / "src/config_signoff.json").write_text(json.dumps(config, indent=2) + "\n")
    state = steps(d / "runs/wokwi")[-1] / "state_out.json"
    shutil.rmtree(d / "runs/signoff", ignore_errors=True)
    (d / "runs/signoff").mkdir()                       # LibreLane wants the directory to exist
    cmd = (f"cd '{d}' && python3 -m librelane --pdk-root '{os.environ['PDK_ROOT']}' --pdk {os.environ['TT_PDK']} "
           f"--run-tag signoff --force-run-dir runs/signoff --hide-progress-bar --with-initial-state '{state}' src/config_signoff.json")
    shell = pathlib.Path(os.environ["RVP_TOOLS"]) / f"librelane-{os.environ['TT_LIBRELANE_VERSION']}/shell.nix"
    with open(d / "signoff.log", "w") as f:
        status = subprocess.run(["nix-shell", str(shell), "--run", cmd], stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL).returncode
    if status:
        raise SystemExit(f"tt_signoff.py: the extra checks did not run, see {d / 'signoff.log'}")
    return json.loads((steps(d / "runs/signoff")[-1] / "state_out.json").read_text())["metrics"]


def flops(netlist):
    """Sequential cells of the final netlist by type."""
    found = {}
    for cell in re.findall(r"^\s*(sg13cmos5l_\w+) \S+ +\(", netlist.read_text(), re.M):
        if re.match(r"sg13cmos5l_(s?df|dlh|dll|lgcp|slgcp)", cell):
            found[cell] = found.get(cell, 0) + 1
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", nargs="?", default="rv32e")
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    d = WORK / args.name
    m = json.loads((steps(d / "runs/wokwi")[-1] / "state_out.json").read_text())["metrics"]
    extra = extra_checks(d)
    m.update({k: v for k, v in extra.items() if k.startswith("klayout__") or k == "design__xor_difference__count"})
    bad, text = [], []

    def zero(key, what):
        v = m.get(key)
        text.append(f"  {what:42s} {'no result' if v is None else v}")
        if v != 0:
            bad.append(f"{what}: {v}")
    zero("route__drc_errors", "routing DRC errors")
    zero("magic__drc_error__count", "Magic DRC errors")
    zero("klayout__drc_error__count", "KLayout DRC errors")
    zero("klayout__antenna_error__count", "KLayout antenna errors")
    zero("antenna__violating__nets", "nets with antenna violations (OpenROAD)")
    zero("design__xor_difference__count", "differences between the two GDS files")
    zero("design__lvs_error__count", "LVS errors")
    zero("magic__illegal_overlap__count", "illegal overlaps")
    table = next((d / "runs/wokwi").glob("*-odb-reportdisconnectedpins/full_disconnected_pins_table.txt")).read_text()
    rows = [[c.strip() for c in line.split("│")[1:-1]] for line in table.split("\n") if line.startswith("│")]
    open_pins = {c for r in rows for c in (r[2], r[4]) if c}
    text.append(f"  {'pins connected to nothing':42s} {len(open_pins)}: {', '.join(sorted(open_pins))}")
    if len(open_pins) != m.get("design__disconnected_pin__count"):
        bad.append(f"disconnected pins: {m.get('design__disconnected_pin__count')} counted, {len(open_pins)} listed")
    if open_pins != UNUSED:
        bad.append("disconnected pins other than the unused inputs of the template: " + ", ".join(sorted(open_pins ^ UNUSED)))
    zero("design__power_grid_violation__count", "power grid violations")
    zero("design__lint_error__count", "lint errors")
    zero("design__lint_warning__count", "lint warnings")
    zero("design__inferred_latch__count", "inferred latches")
    for c in CORNERS:
        row = [m.get(f"timing__{k}__ws__corner:{c}") for k in ("setup", "hold")]
        counts = [m.get(f"design__{k}_violation__count__corner:{c}") for k in ("max_slew", "max_cap", "max_fanout")]
        text.append(f"  {c:22s} setup {row[0]} ns, hold {row[1]} ns, slew {counts[0]}, capacitance {counts[1]}, fanout {counts[2]}")
        bad += [f"worst {k} slack at {c}: {v}" for k, v in zip(("setup", "hold"), row) if v is None or v < 0]
        bad += [f"{k} violations at {c}: {v}" for k, v in zip(("slew", "capacitance"), counts) if v != 0]
    nl = next((d / "tt_submission").glob("*.v"))
    kinds = flops(nl)
    text.append("  sequential cells: " + ", ".join(f"{v} {k}" for k, v in sorted(kinds.items())))
    bad += [f"sequential cells without a reset: {v} {k}" for k, v in kinds.items() if not re.match(r"sg13cmos5l_s?dfr", k)]
    head = [f"# Written by scripts/tt_signoff.py: checks of the layout of '{args.name}' beyond the shuttle's build (docs/spec.md section 9.2).",
            f"# git tree of rtl/: {provenance.rtl_tree()}",
            f"die {m.get('design__die__bbox')} um, core area {m.get('design__core__area')} um^2, utilisation {m.get('design__instance__utilization__stdcell')}",
            f"clock period {json.loads((d / 'src/config_merged.json').read_text())['CLOCK_PERIOD']} ns, {sum(kinds.values())} sequential cells, "
            f"cell area {m.get('design__instance__area__stdcell')} um^2, power at the typical corner {m.get('power__total')} W (vectorless)"]
    out = "\n".join(head + text + (["CLEAN"] if not bad else ["NOT CLEAN"] + [f"  {b}" for b in bad])) + "\n"
    print(out, end="")
    if args.save:
        (REPO / f"results/tiny/{args.name}_signoff.txt").write_text(out, newline="\n")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
