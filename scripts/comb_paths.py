#!/usr/bin/env python3
"""Combinational input-to-output paths of the core and of the FULL macro (docs/spec.md sections
4.6, 4.8 and 8.4; rule P3), and of the caches around it (docs/cache.md, rule X2).

  comb_paths.py [--save]     --save writes results/synth/comb_paths.txt

Yosys synthesises each design to gates and flops. From every output the netlist is followed
backwards to the inputs, stopping at flops; the asynchronous reset ends at a flop's reset pin and
is therefore not among the paths. The list has to be exactly the documented one. The flop types come
from the same netlist: a latch fails the check. In the two designs with a reset pad, that pad may
reach only the two flops of the synchroniser. A copy of the RTL with one forbidden path put in, and
one with the pad in the wrong place, show that the check can fail. The flops without a reset are counted: they have to be the register
file of FULL and the entries of the target buffer (docs/predictor.md section 6). Run it through scripts/comb_paths.sh.
"""
import argparse
import collections
import concurrent.futures as cf
import json
import os
import pathlib
import shutil
import subprocess
import sys

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
OUT = pathlib.Path(os.environ["RVP_WORK"]) / "comb_paths"
MODULES = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_btb", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_core",
           "rvp_timer", "rvp_rst_sync", "rvp_sync2", "rvp_full_top"]
CACHES = ["rvp_cache_ram", "rvp_icache", "rvp_dcache", "rvp_axi_rd", "rvp_axi_wr", "rvp_cache_sys", "rvp_cached_top"]
SMALL = {"I_SETS": 2, "D_SETS": 2, "LINE_WORDS": 4}      # the memories become flops here; the paths do not depend on the size
TINY = {"RV32E": 1, "EXT_M": 0, "RF_RESET": 1}
DESIGNS = {                           # name: (top module, parameters)
    "macro full":  ("rvp_full_top", {}),
    "core full":   ("rvp_core", {}),
    "core btb":    ("rvp_core", {"BTB_ENTRIES": 16}),
    "core tiny1":  ("rvp_core", {**TINY, "FETCH_DEPTH": 1}),
    "core tiny2":  ("rvp_core", {**TINY, "FETCH_DEPTH": 2}),
    "caches":       ("rvp_cache_sys", SMALL),
    "cached macro": ("rvp_cached_top", SMALL),
}
NONE = ("caches", "cached macro")                         # these have no path at all
PAD = ("macro full", "cached macro")                      # rst_ni is a pad: everything else uses the synchronised reset
NO_RESET = {"macro full": 31 * 32, "core full": 31 * 32, "core btb": 31 * 32 + 16 * 20, "core tiny1": 0, "core tiny2": 0}      # the rest is memory of the caches
ALLOWED = {("dmem_rsp_valid_i", "dmem_req_valid_o"), ("dmem_rsp_err_i", "dmem_req_valid_o")}
FAULTS = {                            # what is put in: (design, module, old text, new text)
    "request valid waits for ready": ("core tiny1", "rvp_fetch", "assign imem_req_valid_o = ", "assign imem_req_valid_o = imem_req_ready_i && "),
    "the caches use the reset pad":  ("cached macro", "rvp_cached_top", ".rst_ni(rst_sync_no),", ".rst_ni(rst_ni),"),
}


def netlist(name, fault=None):
    """The paths as {(input port, output port)}, the number of flops of each type, and how many cells rst_ni reaches."""
    top, params = DESIGNS[name]
    d = OUT / (name.replace(" ", "_") + ("_fault" if fault else ""))
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    modules = MODULES + (CACHES if name in NONE else [])
    for m in modules:
        text = (REPO / ("cache/rtl" if m in CACHES else "rtl") / f"{m}.sv").read_text()
        if fault and m == fault[1]:
            assert text.count(fault[2]) == 1
            text = text.replace(fault[2], fault[3])
        (d / f"{m}.sv").write_text(text)
    sets = "".join(f"chparam -set {k} {v} {top}; " for k, v in params.items())
    script = ("read_verilog -sv " + " ".join(f"{m}.sv" for m in modules) +
              f"; {sets}synth -flatten -top {top}; write_json net.json")
    with open(d / "yosys.log", "w") as log:
        subprocess.run(["yosys", "-p", script], cwd=d, stdout=log, stderr=subprocess.STDOUT, check=True)
    mods = json.loads((d / "net.json").read_text())["modules"]
    mod = next(m for m in mods.values() if int(m["attributes"].get("top", "0"), 2))
    driver, flops, reset, on_reset = {}, collections.Counter(), mod["ports"]["rst_ni"]["bits"][0], 0
    for c in mod["cells"].values():
        kind = c["type"].strip("$_")
        inputs = [b for p, bits in c["connections"].items() if c["port_directions"][p] == "input" for b in bits]
        on_reset += reset in inputs
        if "DFF" in kind or "LATCH" in kind:
            flops[kind] += 1
            inputs = []
        for p, bits in c["connections"].items():
            if c["port_directions"][p] == "output":
                for b in bits:
                    driver[b] = inputs
    source = {b: n for n, p in mod["ports"].items() if p["direction"] == "input" for b in p["bits"]}
    paths = set()
    for out, p in mod["ports"].items():
        if p["direction"] != "output":
            continue
        todo, seen = list(p["bits"]), set()
        while todo:
            b = todo.pop()
            if b in seen or isinstance(b, str):     # a string is a constant
                continue
            seen.add(b)
            if b in source:
                paths.add((source[b], out))
            elif b in driver:
                todo += driver[b]
            else:
                raise SystemExit(f"comb_paths.py: {name}: a net without a driver reaches {out}")
    return paths, flops, on_reset


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    head, caches = provenance.rtl_tree(), provenance.tree("cache/rtl")
    lines, bad = [], 0
    with cf.ThreadPoolExecutor(int(os.environ.get("JOBS", "3"))) as pool:
        runs = {n: pool.submit(netlist, n) for n in DESIGNS}
        faulty = {n: pool.submit(netlist, f[0], f) for n, f in FAULTS.items()}
        for name, run in runs.items():
            paths, flops, on_reset = run.result()
            allowed = set() if name in NONE else ALLOWED
            # Yosys names the value a flop is reset to, as in DFF_PN0; without a reset there is no digit.
            no_reset = sum(n for f, n in flops.items() if not any(ch.isdigit() for ch in f))
            ok = paths == allowed and not any("LATCH" in f for f in flops) and (name not in PAD or on_reset == 2) and no_reset == NO_RESET.get(name, no_reset)
            bad += not ok
            lines.append(f"{name}: {'as documented' if ok else 'NOT AS DOCUMENTED'}")
            lines += [f"  {i} -> {o}" + ("" if (i, o) in allowed else "   NOT ALLOWED") for i, o in sorted(paths)]
            lines += [f"  missing: {i} -> {o}" for i, o in sorted(allowed - paths)]
            lines.append(f"  {sum(flops.values())} flops, {no_reset} of them without a reset, no latch" +
                         (f"; the reset pad goes to {on_reset} of them" if name in PAD else ""))
        first, second = (f.result() for f in faulty.values())
    for name, ok in zip(FAULTS, (first[0] - ALLOWED == {("imem_req_ready_i", "imem_req_valid_o")}, second[2] > 2)):
        bad += not ok
        lines.append(f"fault put in ({name}): {'found' if ok else 'NOT FOUND'}")
    text = "\n".join(lines) + "\n"
    print(text, end="")
    if args.save:
        f = REPO / "results/synth/comb_paths.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("# Written by scripts/comb_paths.py: every combinational path from an input to an output of\n"
                     "# the synthesised netlist. Paths of the asynchronous reset end at the flops.\n"
                     f"# git tree of rtl/: {head}, of cache/rtl/: {caches}\n" + text)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
