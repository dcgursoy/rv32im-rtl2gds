#!/usr/bin/env python3
"""Synthesis-only run of rvp_core through LibreLane: a sanity check, not a result.

It answers three questions early: does the flow's own front end read the RTL without a
warning, are there latches or unmapped cells, and roughly how large is the core. The timing is
from before placement, with no wires, and is shown only to notice a gross problem.

  synth.py [--save]     --save writes results/synth/rvp_core.txt

FULL is mapped to sky130_fd_sc_hd and TINY to the IHP library of the open shuttle, both with
the parameters of the final configurations as far as the milestone has them. Run it through
scripts/synth.sh.
"""
import argparse
import concurrent.futures as cf
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
OUT = pathlib.Path(os.environ["RVP_WORK"]) / "synth"
SOURCES = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_fetch", "rvp_muldiv", "rvp_core"]
RUNS = {
    "full": ("sky130A", 10.0, {"EXT_M": 1, "RV32E": 0, "FETCH_DEPTH": 3, "RF_RESET": 0, "RESET_PC": "32'h80000000"}),
    "tiny2": ("ihp-sg13cmos5l", 20.0, {"EXT_M": 0, "RV32E": 1, "FETCH_DEPTH": 2, "RF_RESET": 1, "RESET_PC": "32'h00000000"}),
}


def wrapper(params):
    """A module that only fixes the parameters. The flow's lint step elaborates a top module with
    its default parameters whatever SYNTH_PARAMETERS says, and would look at the wrong core."""
    text = (REPO / "rtl/rvp_core.sv").read_text()
    ports = text[text.index(") (") + 3:text.index("`ifdef RVP_RVFI")]
    names = re.findall(r"(?:input|output)\s+logic\s+(?:\[.*?\]\s*)?(\w+)", ports)
    assert len(names) == 20 and "clk_i" in names
    return ("module rvp_core_synth (" + ports + ");\n  rvp_core #(\n"
            + ",\n".join(f"    .{k}({v})" for k, v in params.items()) + "\n  ) u_core (\n"
            + ",\n".join(f"    .{n}({n})" for n in names) + "\n  );\nendmodule\n")


def run(name):
    pdk, period, params = RUNS[name]
    d = OUT / name
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    (d / "wrapper.sv").write_text(wrapper(params))
    config = {
        "meta": {"version": 3, "flow": "Classic"},
        "DESIGN_NAME": "rvp_core_synth",
        "VERILOG_FILES": [str(REPO / f"rtl/{s}.sv") for s in SOURCES] + [str(d / "wrapper.sv")],
        "CLOCK_PORT": "clk_i",
        "CLOCK_PERIOD": period,
    }
    (d / "config.json").write_text(json.dumps(config, indent=2) + "\n")
    cmd = (f"cd '{d}' && librelane --pdk {pdk} --run-tag run --hide-progress-bar "
           "--to OpenROAD.STAPrePNR config.json")
    with open(d / "log.txt", "w") as log:
        rc = subprocess.run(["bash", REPO / "scripts/with-librelane.sh", cmd], stdout=log, stderr=subprocess.STDOUT).returncode
    states = sorted((d / "runs/run").glob("*/state_out.json"))
    metrics = json.loads(states[-1].read_text())["metrics"] if states else {}
    return rc, metrics, states[-1].parent.name if states else "-"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    head = provenance.rtl_tree()
    with cf.ThreadPoolExecutor(2) as pool:
        results = dict(zip(RUNS, pool.map(run, RUNS)))
    lines, bad = [], 0
    for name, (rc, m, last) in results.items():
        pdk, period, params = RUNS[name]
        lines.append(f"{name}: rvp_core on {pdk}, " + ", ".join(f"{k}={v}" for k, v in params.items()))
        ok = rc == 0 and last.endswith("staprepnr")
        for key, want in (("design__lint_error__count", 0), ("design__lint_warning__count", 0),
                          ("design__inferred_latch__count", 0), ("design__instance_unmapped__count", 0),
                          ("synthesis__check_error__count", 0)):
            value = m.get(key)
            lines.append(f"  {key:36s} {value}")
            ok &= value == want
        for key in ("design__instance__count", "design__instance__area"):
            lines.append(f"  {key:36s} {m.get(key)}")
        for key in sorted(m):
            if key.startswith("timing__setup__ws__corner"):
                lines.append(f"  {key:52s} {m[key]:.2f} ns at a {period:g} ns clock, no wires")
        lines.append(f"  {'as required' if ok else 'NOT AS REQUIRED'} (exit status {rc}, last step {last})")
        bad += not ok
    text = "\n".join(lines) + "\n"
    print(text, end="")
    if args.save:
        f = REPO / "results/synth/rvp_core.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("# Written by scripts/synth.py. Synthesis only: a sanity check, not a physical\n"
                     "# result. Areas are cell areas before placement, in um^2.\n"
                     f"# git tree of rtl/: {head}\n" + text)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
