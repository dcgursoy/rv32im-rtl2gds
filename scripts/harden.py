#!/usr/bin/env python3
"""Place and route of the FULL macro with LibreLane (docs/spec.md section 9.1).

  harden.py run NAME --period NS --util PCT [--density PCT] [--rtl DIR or COMMIT] [--btb N] [--latency FILE]
                     [--variant N] [--with timing] [--set KEY=VALUE...] [--timing-only]
                                    --with adds the settings of flow/full/timing.json; --btb is the number of
                                    entries of the branch target buffer (docs/predictor.md), 0 if it is not given
  harden.py resume NAME             goes on with a run that was interrupted
  harden.py show NAME...            the summary of finished runs
  harden.py table NAME...           one line per run
  harden.py cluster NAME...         median and range of a noise cluster
  harden.py compare LABEL=NAME,NAME... ... [--save FILE]
                                    results/full/clusters_<clock>ns.txt: noise clusters side by side, in the order
                                    of the changes, and which differences the ranges support; --save names another file
  harden.py depth LABEL=COMMIT[+N] ...
                                    results/full/depth.txt: how deep the logic of each version is after synthesis, with a
                                    target buffer of N entries if +N is given
  harden.py record NAME...          results/full/runs.tsv: one row per run with everything of section 9.1
  harden.py save NAME               results/full/final/: configuration, metrics, summary, paths, power and GDS of the reported run
  harden.py save NAME --to DIR      only its summary, paths and power, in another folder
  harden.py path NAME [CORNER]      the worst path of every class with register names, cell by cell;
                                    buffers in a row are one line
  harden.py power NAME              power at the typical corner, with the activity of CoreMark on the
                                    final netlist of a full run
  harden.py pack NAME FILE.tar.gz   what the commands above need of a finished run; unpacked in
                                    $RVP_WORK/full on another machine, they work there too

`run` copies the RTL and flow/full into $RVP_WORK/full/NAME and works there. It stops after the
post-route timing step and compares the clock insertion delay of every corner with the table the
constraints used (latency.tcl). If a corner is off by more than 50 ps, it writes the measured
values into the table of the run and repeats the timing step on the same layout, until they agree.
Then it runs the rest of the flow: IR drop, GDS, DRC twice, XOR, LVS and the checkers. With
--timing-only it leaves that out, and the run is labelled so.

--variant N builds an equivalent design for a noise cluster: the source files in another order and
the instances in the core under other names. The place and route of such a twin can take other decisions,
which shows how much of a difference between two designs is luck. Some twins come out as the same layout
with other names; compare refuses a cluster with such a pair. Small steps of the utilisation keep them apart.

"Signoff clean" is the definition of section 9.1; everything that is missing or wrong is listed. The
exit status is 0 only for a clean run (with --timing-only: only if the timing part is clean).
Only compare, depth, record and save write into the repository. Run through scripts/harden.sh.
"""
import argparse
import collections
import contextlib
import gzip
import hashlib
import io
import json
import os
import pathlib
import random
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "full"
SOURCES = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_btb", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_core",
           "rvp_timer", "rvp_rst_sync", "rvp_sync2", "rvp_full_top"]
CORNERS = [f"{i}_{c}" for i in ("nom", "min", "max") for c in ("tt_025C_1v80", "ss_100C_1v60", "ff_n40C_1v95")]
STA = "OpenROAD.STAPostPNR"
TOLERANCE = 0.05            # ns between the latency table and the measured insertion delay
IO = 0.2                    # share of the period of each port, as in rvp_full_top.sdc
ANNOTATED = 0.95            # share of the pins that need an activity from the simulation for a power figure
DIFFERENT = 5               # per cent of the cells in which two members of a noise cluster have to differ
BUFFER = r"(clk)?(buf|dlybuf|dlygate|dlymetal|inv)|bufbuf|bufinv"


def flow(d, args):
    """One LibreLane call in the run directory. Returns its exit status."""
    cmd = f"cd '{d}' && librelane --pdk sky130A --hide-progress-bar --run-tag run {args} config.json"
    with open(d / "log.txt", "a") as f:
        f.write(f"$ {cmd}\n")
        f.flush()
        return subprocess.run(["bash", REPO / "scripts/with-librelane.sh", cmd], stdout=f, stderr=subprocess.STDOUT,
                              stdin=subprocess.DEVNULL).returncode


def effort(d):
    """Run time in seconds and the memory of the largest process in MB, from the flow's own records of
    each step."""
    seconds = peak = 0
    for f in (d / "runs/run").glob("*/**/runtime.txt"):
        h, m, s = f.read_text().strip().split(":")
        if f.parent.parent.name == "run":
            seconds += int(h) * 3600 + int(m) * 60 + float(s)
    for f in (d / "runs/run").glob("*/**/*.process_stats.json"):
        size, unit = re.fullmatch(r"([\d.]+)([KMG])iB", json.loads(f.read_text())["peak_resources"]["memory_rss"]).groups()
        peak = max(peak, round(float(size) * {"K": 1 / 1024, "M": 1, "G": 1024}[unit]))
    return round(seconds), peak


def step_dirs(d, name):
    """Directories of a step in the order the flow ran them."""
    found = [p for p in (d / "runs/run").glob(f"*-{name}") if re.match(r"\d+-", p.name)]
    return sorted(found, key=lambda p: int(p.name.split("-")[0]))


def last_state(d):
    """state_out.json of the last step that finished; its metrics hold those of all steps before it."""
    return max((d / "runs/run").glob("*/state_out.json"), key=lambda p: int(p.parent.name.split("-")[0]))


def insertion(sta):
    """Clock insertion delay per corner: the middle between the earliest and the latest register."""
    result = {}
    for c in CORNERS:
        text = (sta / c / "clock.rpt").read_text()
        part = text[text.index("Clock clk\n"):]
        m = re.search(r"rise -> rise.*?-{5,}\s*\n\s*([\d.]+)\s+([\d.]+)\s+latency", part, re.S)
        result[c] = (float(m.group(1)) + float(m.group(2))) / 2
    return result


def read_table(f):
    return {k: float(v) for k, v in re.findall(r"^\s+(\w+_\w+C_\w+)\s+([\d.]+)$", f.read_text(), re.M)}


def write_table(f, values, source):
    f.write_text("# Clock insertion delay per corner in ns: the source latency of the virtual clock in\n"
                 "# rvp_full_top.sdc. Written by scripts/harden.py from the clock report of a signoff run.\n"
                 f"# {source}\narray set insertion {{\n" + "".join(f"  {c} {v:.3f}\n" for c, v in values.items()) + "}\n")


def classes(sta, corner):
    """Worst slack, start, end, logic cells and buffers for each path class, setup and hold. The
    register at the start and the clock tree are not counted; delay cells count as buffers."""
    result = {}
    text = (sta / corner / "classes.rpt").read_text()
    for part in text.split("=== class ")[1:]:
        name, delay = part.split("\n", 1)[0].split()
        paths = []
        for p in part.split("Startpoint: ")[1:]:
            slack = float(re.search(r"(-?[\d.]+)\s+slack", p).group(1))
            start, end = p.split()[0], re.search(r"Endpoint: (\S+)", p).group(1)
            # Recovery and removal are the class `reset`; the timer reports them among r2r as well.
            if name == "r2r" and "Path Group: asynchronous" in p:
                continue
            data = p.split("data arrival time")[0]
            if name in ("r2r", "r2out", "reset"):
                data = data[data.index(f" {start}/CLK "):]
            cells = dict(re.findall(r" (\S+)/\w+ \(sky130_fd_sc_hd__(\w+)\)", data))
            cells = [c for i, c in cells.items() if i not in (start, end)]
            buffers = sum(re.match(BUFFER, c) is not None for c in cells)
            paths.append((slack, start, end, len(cells) - buffers, buffers))
        result[(name, delay)] = min(paths) if paths else None
    return result


def netlist_file(d):
    """The netlist the last timing step read. The recorded path is absolute, and the run may have moved."""
    nl = json.loads((step_dirs(d, "openroad-stapostpnr")[-1] / "state_in.json").read_text())["nl"]
    return d / "runs/run" / nl.split("/runs/run/", 1)[1]


def neighbourhoods(d):
    """Every cell of the final netlist as its type and, pin by pin, the types and pins on the same net.
    Names do not count: two layouts that differ in nothing but names give the same collection."""
    cells = {i: c for i, c in netlist(d).items() if not re.search(r"__(fill|decap|tap)", c[0])}
    nets = collections.defaultdict(list)
    for cell, pins in cells.values():
        for pin, net in pins.items():
            nets[net].append(f"{cell}.{pin}")
    text = {net: ",".join(sorted(on)) if len(on) <= 40 else f"{len(on)} pins" for net, on in nets.items()}
    return collections.Counter(cell + "|" + "|".join(f"{pin}:{text[net]}" for pin, net in sorted(pins.items())) for cell, pins in cells.values())


def netlist_hash(d):
    """Identity of the final netlist without its names."""
    return hashlib.sha256("\n".join(f"{n} {c}" for c, n in sorted(neighbourhoods(d).items())).encode()).hexdigest()[:12]


def difference(a, b):
    """Share of the cells of one layout that have no counterpart in the other, in per cent."""
    return 100 * (a - b).total() / a.total()


def netlist(d):
    """The final netlist as {instance: (cell, {pin: net})}."""
    return {name: (cell, dict(re.findall(r"\.(\w+)\(\s*(.*?)\s*\)", pins, re.S)))
            for cell, name, pins in re.findall(r"^\s*(sky130_\w+) (\S+) +\((.*?)\);", netlist_file(d).read_text(), re.M | re.S)}


OUTPUTS = ("X", "Y", "Q", "Q_N", "HI", "LO", "COUT", "SUM", "GCLK")


def source_of(cells, net):
    """Follows a net back through buffers and inverters to the net where it starts."""
    drivers = {p[o]: (c, p) for c, p in cells.values() for o in OUTPUTS if o in p}
    while net in drivers and "A" in drivers[net][1] and not {"B", "A1", "A_N", "S"} & set(drivers[net][1]):
        net = drivers[net][1]["A"]
    return net


def exceptions(cells, unconstrained, unannotated):
    """Which of the listed endpoints and drivers are not explained by the netlist. An endpoint without
    a constraint has to be the synchroniser flop behind the interrupt pad; a driver without
    parasitics must drive nothing."""
    odd = []
    for pin in unconstrained:
        inst, name = pin.rsplit("/", 1)
        if source_of(cells, cells[inst][1].get(name, "")) != "irq_ext_i":
            odd.append(f"unconstrained endpoint {pin}")
    uses = {}
    for _, pins in cells.values():
        for net in pins.values():
            uses[net] = uses.get(net, 0) + 1
    for pin in unannotated:
        inst, name = pin.rsplit("/", 1)
        net = cells[inst][1].get(name, "") if inst in cells else None
        if net is None or uses.get(net, 0) > 1:
            odd.append(f"no parasitics at {pin}")
    return odd


def fanout(sta):
    """Pins above the fanout limit, {pin: fanout}, over all corners."""
    found = {}
    for c in CORNERS:
        text = (sta / c / "checks.rpt").read_text()
        for part in re.findall(r"^max fanout\n(.*?)\n\n\n?(?=\S|$)", text, re.M | re.S):
            found.update({p: int(n) for p, n in re.findall(r"^(\S+)\s+\d+\s+(\d+)\s.*VIOLATED", part, re.M)})
    return found


def problems(m, sta, table, measured, timing_only, status, cells):
    """Everything that keeps a run from being signoff clean."""
    bad = []

    def zero(key, what):
        if m.get(key) != 0:
            bad.append(f"{what}: {m.get(key, 'no result')}")
    for c in CORNERS:
        if abs(table[c] - measured[c]) > TOLERANCE:
            bad.append(f"clock latency table at {c}: {table[c]:.3f} ns, measured {measured[c]:.3f} ns")
        for key, what in (("timing__setup__ws", "setup"), ("timing__hold__ws", "hold")):
            v = m.get(f"{key}__corner:{c}")
            if v is None or v < 0:
                bad.append(f"worst {what} slack at {c}: {v}")
        for key in ("max_slew", "max_cap"):
            zero(f"design__{key}_violation__count__corner:{c}", f"{key} violations at {c}")
        # check_setup: the only inputs without a delay are the two asynchronous pads, which have a
        # false path instead. Every other warning has to be explained by the netlist.
        text = (sta / c / "checks.rpt").read_text()
        setup = text[text.rindex("check_setup"):].split("\n", 2)[2]
        unconstrained = []
        for part in setup.split("Warning: ")[1:]:
            title, listed = part.split("\n", 1)
            listed = re.findall(r"^ +(\S+)$", listed, re.M)
            if "missing set_input_delay" in title:
                bad += [f"no input delay at {c}: {x}" for x in listed if x not in ("rst_ni", "irq_ext_i")]
            elif "unconstrained endpoint" in title and str(len(listed)) in title:
                unconstrained = listed
            else:
                bad.append(f"check_setup at {c}: {title} {', '.join(listed[:8])}")
        annotation = re.search(r"^Found (\d+) unannotated drivers\.\n(.*?)^Found (\d+) partially unannotated drivers\.\n(.*?)^=", text, re.M | re.S)
        if annotation is None or annotation.group(3) != "0":
            bad.append(f"parasitics at {c}: {'some nets are annotated in part' if annotation else 'no annotation report'}")
        else:
            drivers = re.findall(r"^ (\S+)$", annotation.group(2), re.M)
            if len(drivers) != int(annotation.group(1)):
                bad.append(f"parasitics at {c}: {annotation.group(1)} drivers without, {len(drivers)} listed")
            bad += [f"{x} at {c}" for x in exceptions(cells, unconstrained, drivers)]
    zero("route__drc_errors", "routing DRC errors")
    zero("antenna__violating__nets", "nets with antenna violations")
    zero("antenna__violating__pins", "pins with antenna violations")
    zero("design__lint_error__count", "lint errors")
    zero("design__lint_warning__count", "lint warnings")
    zero("design__disconnected_pin__count", "disconnected pins")
    zero("design__power_grid_violation__count", "power grid violations")
    if not timing_only:
        zero("magic__drc_error__count", "Magic DRC errors")
        zero("klayout__drc_error__count", "KLayout DRC errors")
        zero("design__xor_difference__count", "XOR differences")
        zero("design__lvs_error__count", "LVS errors")
        zero("magic__illegal_overlap__count", "illegal overlaps")
    for c in CORNERS:
        found = classes(sta, c)
        for key in [(n, x) for n in ("r2r", "in2r", "r2out", "in2out", "reset") for x in ("max", "min")]:
            path = found.get(key)
            if path is None:
                bad.append(f"no {key[0]} {key[1]} path reported at {c}")
            elif path[0] < 0:
                bad.append(f"class {key[0]} {key[1]} at {c}: slack {path[0]:.3f}")
    if status:
        bad.append(f"the flow ended with exit status {status}")
    return bad


def summarise(d, info):
    """Collects one run into summary.json and returns it."""
    sta = step_dirs(d, "openroad-stapostpnr")[-1]
    last = last_state(d)
    m = json.loads(last.read_text())["metrics"]
    table, measured = read_table(d / "latency.tcl"), insertion(sta)
    period = info["period"]
    worst = {}
    for c in CORNERS:
        for (name, delay), path in classes(sta, c).items():
            if path and ((name, delay) not in worst or path[0] < worst[(name, delay)][1][0]):
                worst[(name, delay)] = (c, path)
    limits = {}                        # the smallest period each class allows
    for name, share in (("r2r", 0), ("in2r", IO), ("r2out", IO), ("in2out", 2 * IO), ("reset", 0)):
        if (name, "max") in worst:
            limits[name] = period - worst[(name, "max")][1][0] / (1 - share)
    cells = {k: v for k, v in m.items() if k.startswith("design__instance__count__stdcell") or k.startswith("design__instance__area__stdcell")
             or k.startswith("design__instance__count__class") or k.startswith("design__instance__area__class")}
    bad = problems(m, sta, table, measured, info["timing_only"], info["status"], netlist(d))
    result = dict(info, last_step=last.parent.name, netlist=netlist_hash(d), latency_table=table, latency_measured=measured,
                  period_limits=limits, headline_period=max(limits.values()),
                  worst={f"{n} {x}": {"corner": c, "slack": p[0], "from": p[1], "to": p[2], "cells": p[3], "buffers": p[4]} for (n, x), (c, p) in worst.items()},
                  setup={c: m.get(f"timing__setup__ws__corner:{c}") for c in CORNERS},
                  hold={c: m.get(f"timing__hold__ws__corner:{c}") for c in CORNERS},
                  die=m.get("design__die__bbox"), core=m.get("design__core__bbox"), core_area=m.get("design__core__area"),
                  die_area=m.get("design__die__area"), utilisation=m.get("design__instance__utilization"), cells=cells,
                  violations={x: max((m.get(f"design__{x}_violation__count__corner:{c}") or 0) for c in CORNERS) for x in ("max_slew", "max_cap")},
                  drc={k: m.get(k) for k in ("route__drc_errors", "antenna__violating__nets", "magic__drc_error__count", "klayout__drc_error__count",
                                             "design__xor_difference__count", "design__lvs_error__count")},
                  power_corner={c: m.get(f"power__total__corner:{c}") for c in CORNERS}, power=m.get("power__total"), wirelength=m.get("route__wirelength"), fanout=fanout(sta), problems=bad, clean=not bad)
    (d / "summary.json").write_text(json.dumps(result, indent=1) + "\n")
    return result


def show(r):
    out = [f"{r['name']}: period {r['period']} ns, utilisation {r['util']} %, "
           f"{'post-route timing only' if r['timing_only'] else 'full flow'}, rtl {r['rtl_tree']}, netlist {r['netlist']}"
           + (f", target buffer of {r['btb']} entries" if r.get("btb") else "")]
    out.append(f"  {r['seconds'] / 60:.0f} min, largest process {r['peak_mb']} MB, timing step run {r['sta_runs']} times")
    out.append(f"  core area {r['core_area']} um^2, die {r['die']}, utilisation reached {r['utilisation']}")
    for name, limit in r["period_limits"].items():
        w = r["worst"][f"{name} max"]
        out.append(f"  {name:6s} needs {limit:6.2f} ns ({1000 / limit:5.1f} MHz): slack {w['slack']:.3f} at {w['corner']}, "
                   f"{w['cells']} cells and {w['buffers']} buffers, {w['from']} -> {w['to']}")
    if "reset min" in r["worst"]:
        w = r["worst"]["reset min"]
        out.append(f"  worst removal slack {w['slack']:.3f} ns at {w['corner']}")
    if r["fanout"]:
        out.append(f"  {len(r['fanout'])} pins above the fanout limit of 10, at most {max(r['fanout'].values())}: "
                   + ", ".join(f"{p} {n}" for p, n in sorted(r["fanout"].items(), key=lambda t: -t[1])[:12]))
    hold = min((v, c) for c, v in r["hold"].items() if v is not None)
    out.append(f"  worst hold slack {hold[0]:.3f} ns at {hold[1]}")
    out.append("  CLEAN" if r["clean"] else "  NOT CLEAN\n" + "\n".join(f"    {b}" for b in r["problems"]))
    return "\n".join(out)


def registers(d):
    """{instance: register}. In the synthesised netlist every flop still has the name of its RTL signal."""
    synth = next((d / "runs/run").glob("*-yosys-synthesis/*.nl.v")).read_text()
    return {i: q.strip().lstrip("\\") for i, q in re.findall(r"^\s*sky130_fd_sc_hd__\w*df\w+ (\S+) \(.*?\.Q\((.*?)\)", synth, re.M | re.S)}


def flops(d):
    """({cell type: count}, registers without a reset outside the register file) of the synthesised netlist
    (docs/spec.md section 6, check 4)."""
    synth = next((d / "runs/run").glob("*-yosys-synthesis/*.nl.v")).read_text()
    found = re.findall(r"^\s*sky130_fd_sc_hd__(\w*df\w+?)_\d+ \S+ \(.*?\.Q\((.*?)\)", synth, re.M | re.S)
    return collections.Counter(k for k, _ in found), [q for k, q in found if not re.search("dfr|dfs|dfb", k) and ".u_regfile." not in q]


def paths(d, corner, step=None):
    """The worst setup path of each class."""
    names = registers(d)
    sta = step or step_dirs(d, "openroad-stapostpnr")[-1] / corner
    for part in (sta / "classes.rpt").read_text().split("=== class ")[1:]:
        name, delay = part.split("\n", 1)[0].split()
        found = [p for p in part.split("Startpoint: ")[1:] if name != "r2r" or "Path Group: asynchronous" not in p]
        if delay != "max" or not found:
            continue
        p = min(found, key=lambda p: float(re.search(r"(-?[\d.]+)\s+slack", p).group(1)))
        start, end = p.split()[0], re.search(r"Endpoint: (\S+)", p).group(1)
        print(f"{name}: slack {re.search(r'(-?[0-9.]+) +slack', p).group(1)} ns, {names.get(start, start)} -> {names.get(end, end)}")
        data = p.split("data arrival time")[0]
        if name in ("r2r", "r2out", "reset"):
            data = data[data.index(f" {start}/CLK "):]
        at, run, lines = None, [], []
        for m in re.finditer(r"([\d.]+) [v^] (\S+)/(\w+) \(sky130_fd_sc_hd__(\w+)\)(?:\n\s+(\S.*?) \(net\))?", data):
            time_, inst, pin, cell, net = float(m.group(1)), *m.groups()[1:]
            if net is None:
                at = time_ if at is None else at
                continue
            named = "" if re.fullmatch(r"_\d+_|net\d+", net) else f"   {net}"
            if re.match(BUFFER, cell) and inst != start:
                run.append((inst, cell, time_, named))
                continue
            if run:
                lines.append(f"  {run[-1][2]:7.3f}  {len(run)} buffers{run[-1][3]}")
                run = []
            lines.append(f"  {time_:7.3f}  {cell}{named}")
        if run:
            lines.append(f"  {run[-1][2]:7.3f}  {len(run)} buffers{run[-1][3]}")
        print("\n".join(lines))


def make_variant(d, n, sources):
    """An equivalent of the RTL in directory d; returns the order of its source files. The package
    has to stay first."""
    rng = random.Random(n)
    order = sources[1:]
    rng.shuffle(order)
    prefix = "".join(rng.choice("abcdefghjkmnpqrstvwxyz") for _ in range(3))
    names = {m for s in sources for m in re.findall(r"\bu_[a-z]\w*(?=\s*\()", (d / f"{s}.sv").read_text(encoding="utf-8"))}
    for s in sources:
        f = d / f"{s}.sv"
        text = f.read_text(encoding="utf-8")
        for name in names:
            text = re.sub(rf"\b{name}\b", f"{prefix}_{name[2:]}", text)
        f.write_text(text, encoding="utf-8")
    return [sources[0], *order]


def prepare(args):
    """The run directory with RTL, constraints and configuration. Returns it and what is known about the run."""
    d = WORK / args.name
    if d.exists():
        raise SystemExit(f"harden.py: {d} exists; choose another name or delete it")
    (d / "rtl").mkdir(parents=True)
    with tempfile.TemporaryDirectory() as tmp:
        rtl, tree = REPO / "rtl", None
        if args.rtl and pathlib.Path(args.rtl).is_dir():
            rtl = tree = pathlib.Path(args.rtl)
        elif args.rtl:
            tree = subprocess.run(["git", "-C", REPO, "rev-parse", "--short=12", f"{args.rtl}:rtl"], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(f"git -C '{REPO}' archive {tree} | tar -x -C {tmp}", shell=True, check=True)
            rtl = pathlib.Path(tmp)
        sources = [s for s in SOURCES if s != "rvp_btb" or (rtl / f"{s}.sv").exists()]      # older versions have no buffer
        for s in sources:
            shutil.copy(rtl / f"{s}.sv", d / "rtl")
    if args.variant:
        sources = make_variant(d / "rtl", args.variant, sources)
    for f in (REPO / "flow/full").iterdir():
        shutil.copy(f, d)
    if args.latency:
        shutil.copy(args.latency, d / "latency.tcl")
    config = json.loads((d / "config.json").read_text())
    config.update({"VERILOG_FILES": [f"dir::rtl/{s}.sv" for s in sources], "CLOCK_PERIOD": args.period, "FP_CORE_UTIL": args.util})
    if args.density:
        config["PL_TARGET_DENSITY_PCT"] = args.density
    if args.btb:
        config["SYNTH_PARAMETERS"] = [f"BTB_ENTRIES={args.btb}"]
    if args.more:
        config.update(json.loads((d / f"{args.more}.json").read_text()))
    for item in args.set:
        key, value = item.split("=", 1)
        try:
            config[key] = json.loads(value)
        except json.JSONDecodeError:
            config[key] = value
    (d / "config.json").write_text(json.dumps(config, indent=2) + "\n")
    info = {"name": args.name, "period": args.period, "util": args.util, "settings": [f"{args.more}.json"] * bool(args.more) + args.set, "variant": args.variant, "timing_only": args.timing_only,
            "rtl_tree": str(tree or provenance.rtl_tree()), "btb": args.btb}
    (d / "info.json").write_text(json.dumps(info, indent=1) + "\n")
    return d, info


def depth(versions):
    """How deep the mapper makes the logic of each version (LABEL=COMMIT, or COMMIT+N with a target buffer of N entries), with
    its own estimate of the delay. Three of the renamed variants of each, to see whether the mapper reacts to names as place and route does."""
    lines = []
    for version in versions:
        label, ref = version.split("=")
        ref, _, btb = ref.partition("+")
        found = []
        for variant in (1, 2, 4):
            d = WORK / "depth" / f"{label}_{variant}"
            shutil.rmtree(d, ignore_errors=True)
            # Through the parser, so that no argument of `run` can be forgotten here
            d, info = prepare(parser().parse_args(["run", f"depth/{label}_{variant}", "--rtl", ref, "--period", "17", "--util", "45",
                                                   "--btb", btb or "0", "--variant", str(variant), "--timing-only"]))
            if flow(d, "--to Yosys.Synthesis"):
                raise SystemExit(f"harden.py: synthesis failed, see {d}/log.txt")
            log = (step_dirs(d, "yosys-synthesis")[-1] / "yosys-synthesis.log").read_text()
            levels = re.findall(r"ABC: netlist .*?lev = *(\d+)", log)
            delay = re.findall(r'WireLoad = "none".*?Delay = +([\d.]+)', log)
            found.append((int(levels[-1]), float(delay[-1]) / 1000))
        lines.append(f"{label:5s} {info['rtl_tree']:14s}" + "".join(f"{l:8d} /{ns:6.2f}" for l, ns in found)
                     + f"{statistics.median(l for l, _ in found):10d} /{statistics.median(ns for _, ns in found):6.2f}")
        print(lines[-1], flush=True)
    (REPO / "results/full/depth.txt").write_text(
        "# Written by scripts/harden.py depth: the deepest path of the synthesised logic, as ABC reports it after mapping:\n"
        "# logic levels / delay in ns (typical corner, no wires). Synthesis only, at 17 ns.\n"
        f"{'':5s} {'git tree':14s}{'variant 1':>16s}{'variant 2':>16s}{'variant 4':>16s}{'median':>18s}\n" + "\n".join(lines) + "\n")


def finish(d, info):
    """Runs what a prepared or interrupted run still needs, and writes its summary."""
    steps = sorted((p for p in (d / "runs/run").glob("[0-9]*-*")), key=lambda p: int(p.name.split("-")[0]))
    done = [p for p in steps if (p / "state_out.json").exists()]
    broken = [p for p in steps if p not in done]
    if broken:
        # An interrupted step is started again from the state before it. What it left is kept
        # beside the run. The flow numbers the steps that occur more than once.
        step = json.loads((broken[0] / "config.json").read_text())["meta"]["step"]
        step += re.fullmatch(r"\d+-.*?((?:-\d+)?)", broken[0].name).group(1)
        for p in broken:
            shutil.move(p, d / f"interrupted-{p.name}-{int(time.time())}")
        late = any("openroad-stapostpnr" in p.name for p in done)
        status = flow(d, f"--from {step} {'' if late else '--to ' + STA} --with-initial-state '{done[-1] / 'state_out.json'}'")
    else:
        status = 0 if any("openroad-stapostpnr" in p.name for p in done) else flow(d, f"--to {STA}")
    runs = len(step_dirs(d, "openroad-stapostpnr"))
    while status == 0 and runs < 5:
        table, measured = read_table(d / "latency.tcl"), insertion(step_dirs(d, "openroad-stapostpnr")[-1])
        if all(abs(table[c] - measured[c]) <= TOLERANCE for c in CORNERS):
            break
        write_table(d / "latency.tcl", measured, f"Run {info['name']}, period {info['period']} ns, utilisation {info['util']} %.")
        before = step_dirs(d, "openroad-rcx")[-1] / "state_out.json"
        status, runs = flow(d, f"--from {STA} --to {STA} --with-initial-state '{before}'"), runs + 1
    if status == 0 and not info["timing_only"] and not step_dirs(d, "checker-lvs"):
        status = flow(d, "--from OpenROAD.IRDropReport")
    seconds, peak = effort(d)
    info.update(status=status, seconds=seconds, peak_mb=peak, sta_runs=runs)
    (d / "info.json").write_text(json.dumps(info, indent=1) + "\n")
    if not step_dirs(d, "openroad-stapostpnr"):
        print(f"{info['name']}: the flow stopped before the post-route timing step, exit status {status}, see {d}/log.txt")
        return 1
    r = summarise(d, info)
    print(show(r), flush=True)
    return 0 if r["clean"] else 1


def table(names):
    print(f"{'run':24s}{'T':>6s}{'util':>6s}{'r2r':>7s}{'in2r':>7s}{'r2out':>7s}{'in2out':>7s}{'hold':>7s}{'core um2':>10s}{'min':>5s}{'MB':>6s}  state")
    for n in names:
        r = json.loads((WORK / n / "summary.json").read_text())
        lim = r["period_limits"]
        print(f"{n:24s}{r['period']:6.1f}{r['util']:6.0f}" + "".join(f"{lim.get(k, 0):7.2f}" for k in ("r2r", "in2r", "r2out", "in2out"))
              + f"{min(v for v in r['hold'].values() if v is not None):7.3f}{r['core_area'] or 0:10.0f}{r['seconds'] / 60:5.0f}{r['peak_mb']:6d}  "
              + ("clean" if r["clean"] else f"{len(r['problems'])} problems") + (", timing only" if r["timing_only"] else ""))


def record(names):
    """One row per run. Areas in um^2, times in ns. Cells: logic is everything but fill, tap and antenna cells."""
    rows = []
    for n in names:
        r = summarise(WORK / n, json.loads((WORK / n / "info.json").read_text()))
        cls = {x: (r["cells"].get(f"design__instance__count__class:{x}", 0), r["cells"].get(f"design__instance__area__class:{x}", 0))
               for x in ("fill_cell", "tap_cell", "antenna_cell")}
        count = r["cells"]["design__instance__count__stdcell"] - cls["tap_cell"][0] - cls["antenna_cell"][0]
        area = r["cells"]["design__instance__area__stdcell"] - cls["tap_cell"][1] - cls["antenna_cell"][1]
        lim = r["period_limits"]
        r2r, ports = lim["r2r"], max(v for k, v in lim.items() if k != "r2r")
        row = {"run": n, "rtl": r["rtl_tree"], "netlist": r["netlist"], "target buffer": r.get("btb", 0), "variant": r["variant"], "settings": " ".join(r["settings"]) or "-",
               "period": r["period"], "util asked": r["util"], "util reached": round(100 * r["utilisation"], 1), "die area": round(r["die_area"]),
               "core area": round(r["core_area"]), "logic cells": count, "logic area": round(area),
               **{f"{x.split('_')[0]} cells": f"{c[0]} ({c[1]:.0f})" for x, c in cls.items()},
               "r2r needs": round(r2r, 2), "Fmax r2r MHz": round(1000 / r2r, 1), "ports need": round(ports, 2), "headline MHz": round(1000 / max(r2r, ports), 1),
               **{f"setup {c}": round(v, 3) for c, v in r["setup"].items()}, **{f"hold {c}": round(v, 3) for c, v in r["hold"].items()},
               **{f"mW {c}": round(1000 * v, 2) for c, v in r["power_corner"].items() if v is not None},
               "slew viol": r["violations"]["max_slew"], "cap viol": r["violations"]["max_cap"], "fanout > 10": len(r["fanout"]),
               **{k.split("__")[0] + " " + k.split("__")[1]: "-" if v is None else v for k, v in r["drc"].items()},
               "minutes": round(r["seconds"] / 60), "MB": r["peak_mb"],
               "state": ("clean" if r["clean"] else "not clean") + (", post-route timing only" if r["timing_only"] else "")}
        rows.append(row)
    head = list(rows[0])
    out = REPO / "results/full/runs.tsv"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\t".join(head) + "\n" + "".join("\t".join(str(r.get(h, "-")) for h in head) + "\n" for r in rows))
    print(f"{out}: {len(rows)} runs")


def save(name, to=None):
    d, out = WORK / name, pathlib.Path(to) if to else REPO / "results/full/final"
    info = json.loads((d / "info.json").read_text())
    r = summarise(d, info)
    if to:
        out.mkdir(parents=True, exist_ok=True)
    else:
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir(parents=True)
        last = last_state(d)
        metrics = {k: v for k, v in json.loads(last.read_text())["metrics"].items() if "__iter:" not in k}
        (out / "metrics.json").write_text(json.dumps(metrics, indent=1, sort_keys=True) + "\n")
        shutil.copy(d / "config.json", out)
        shutil.copy(d / "latency.tcl", out)
    kinds, odd = flops(d)
    entries = info.get("btb", 0)            # tag and target of an entry have no reset (docs/predictor.md section 6)
    if entries and len(odd) == 20 * entries:
        kinds[f"of them tags and targets of the {entries} entries of the target buffer"] = len(odd)
        odd = []
    (out / "summary.txt").write_text(f"# Written by scripts/harden.py. git tree of rtl/: {r['rtl_tree']}\n{show(r)}\n"
                                     "  flops of the synthesised netlist: " + ", ".join(f"{n} {k}" for k, n in sorted(kinds.items()))
                                     + f"; without a reset outside the register file: {len(odd)}\n")
    text = io.StringIO()
    with contextlib.redirect_stdout(text):
        paths(d, "max_ss_100C_1v60")
    (out / "paths.txt").write_text("# Written by scripts/harden.py: the slowest path of every class at max_ss_100C_1v60, time in ns from the clock\n"
                                   "# source, one line per cell; buffers in a row are one line.\n" + text.getvalue())
    if (d / "power.txt").exists():
        (out / "power.txt").write_text(f"# Written by scripts/harden.py: CoreMark at {r['period']:g} ns, nom_tt_025C_1v80, activity of the gate-level simulation, W.\n"
                                       + (d / "power.txt").read_text())
    gds = next((d / "runs/run/final/gds").glob("*.gds")).read_bytes()
    if not to:
        with open(out / "rvp_full_top.gds.gz", "wb") as f, gzip.GzipFile("", "wb", 9, f, mtime=0) as z:    # the same bytes every time
            z.write(gds)
    with open(out / "summary.txt", "a") as f:
        f.write(f"  {'the GDS, which is not in the repository' if to else 'rvp_full_top.gds.gz'}: {len(gds)} bytes{'' if to else ' unpacked'}, sha256 {hashlib.sha256(gds).hexdigest()}\n")
    print((out / "summary.txt").read_text(), end="")
    return 0 if r["clean"] and not odd else 1


def cluster(names):
    """Median and range of the period each path class needs, over the members of a cluster."""
    runs = [json.loads((WORK / n / "summary.json").read_text()) for n in names]
    print(f"{len(runs)} runs, {len({r['netlist'] for r in runs})} different netlists, rtl {', '.join(sorted({r['rtl_tree'] for r in runs}))}")
    for key in ("r2r", "in2r", "r2out", "in2out", "reset", "headline"):
        v = [r["headline_period"] if key == "headline" else r["period_limits"][key] for r in runs]
        print(f"  {key:9s} median {statistics.median(v):6.2f} ns, range {min(v):6.2f} to {max(v):6.2f}")
    v = [r["cells"].get("design__instance__area__stdcell", 0) for r in runs]
    print(f"  cell area median {statistics.median(v):.0f} um^2, range {min(v):.0f} to {max(v):.0f}")
    for r in runs:
        w = max(r["period_limits"], key=r["period_limits"].get)
        p = r["worst"][f"{w} max"]
        print(f"  {r['name']}: {w} {r['period_limits'][w]:.2f} ns, {p['cells']} cells and {p['buffers']} buffers, {p['from']} -> {p['to']}")


def logic_cells(d):
    """Cells of the synthesised netlist that are not flops. Two members with the same number had the same result of synthesis."""
    synth = next((d / "runs/run").glob("*-yosys-synthesis/*.nl.v")).read_text()
    return sum("df" not in k for k in re.findall(r"^\s*sky130_fd_sc_hd__(\w+?)_\d+ ", synth, re.M))


def over_capacitance(d):
    """The pins that drive more capacitance than their cell may, at any corner."""
    return {p for f in (d / "runs/run").glob("*-openroad-stapostpnr/*/checks.rpt")
            for t in re.findall(r"^Pin +Limit +Cap +Slack\n(.*?)^=", f.read_text(), re.M | re.S) for p in re.findall(r"^(\S+) .*VIOLATED", t, re.M)}


def compare(groups, save=None):
    """Noise clusters side by side. A difference counts only if the ranges of the two clusters do not overlap."""
    keys = {"r2r": "register to register", "ports": "port-limited", "headline": "the larger of the two"}
    data, out, distances = [], [], []
    for g in groups:
        label, names = g.split("=")
        runs = [summarise(WORK / n, json.loads((WORK / n / "info.json").read_text())) for n in names.split(",")]
        around = [neighbourhoods(WORK / n) for n in names.split(",")]
        apart = min((difference(a, b) for i, a in enumerate(around) for b in around[i + 1:]), default=100)
        if len({(r["rtl_tree"], r.get("btb", 0)) for r in runs}) != 1 or apart < DIFFERENT:
            raise SystemExit(f"harden.py: {label}: two members share all but {apart:.1f} % of their cells, or the RTL or its target buffer is not the same")
        distances.append(f"{label} {apart:.0f} %")
        v = {"r2r": [r["period_limits"]["r2r"] for r in runs],
             "ports": [max(x for k, x in r["period_limits"].items() if k != "r2r") for r in runs]}
        v["headline"] = [max(a, b) for a, b in zip(v["r2r"], v["ports"])]
        v["area"] = [r["cells"].get("design__instance__area__stdcell", 0) for r in runs]
        data.append((label, runs, v))
    settings = {(r["period"], " ".join(r["settings"])) for _, runs, _ in data for r in runs}
    members = {tuple((r["variant"], r["util"]) for r in runs) for _, runs, _ in data}
    if len(settings) != 1 or len(members) != 1:
        raise SystemExit(f"harden.py: not comparable, settings {settings}, members {members}")
    period, more = settings.pop()
    out.append(f"clock {period} ns{', ' + more if more else ''}, slow corner; members of every cluster (variant at utilisation): "
               + ", ".join(f"{v} at {u:g} %" for v, u in members.pop()))
    out.append(f"cells without a counterpart in the most similar other member: {', '.join(distances)}")
    for key, text in keys.items():
        out += ["", f"period needed, {text} (ns)", f"  {'rtl':22s}{'median':>8s}{'lowest':>8s}{'highest':>8s}{'MHz':>7s}   against the row before    against the first row"]
        for i, (label, runs, v) in enumerate(data):
            row = f"  {label + ' ' + runs[0]['rtl_tree'][:12]:22s}{statistics.median(v[key]):8.2f}{min(v[key]):8.2f}{max(v[key]):8.2f}{1000 / statistics.median(v[key]):7.1f}"
            for other in ((data[i - 1][2], data[0][2]) if i else ()):
                gain = 100 * (statistics.median(other[key]) / statistics.median(v[key]) - 1)
                apart = max(v[key]) < min(other[key]) or min(v[key]) > max(other[key])
                row += f"   {gain:+6.1f} % {'ranges apart' if apart else 'overlap':>13s}"
            out.append(row)
    if len(data) > 1:
        out += ["", "each member against the same member of the first row, the larger of the two (ns more)", f"  {'rtl':22s}{'median':>8s}{'lowest':>8s}{'highest':>8s}"]
        order = lambda runs: [json.loads((WORK / r["name"] / "config.json").read_text())["VERILOG_FILES"] for r in runs]
        for label, runs, v in data[1:]:
            if order(runs) != order(data[0][1]):      # another list of files: the same variant number stands for another order and other names
                out.append(f"  {label + ' ' + runs[0]['rtl_tree'][:12]:22s}no pairs: another list of source files, so a variant is another order of them")
                continue
            more = [a - b for a, b in zip(v["headline"], data[0][2]["headline"])]
            out.append(f"  {label + ' ' + runs[0]['rtl_tree'][:12]:22s}{statistics.median(more):+8.2f}{min(more):+8.2f}{max(more):+8.2f}   slower in {sum(x > 0 for x in more)} of {len(more)}")
    out += ["", f"violations at this clock{'':8s}setup      slew  capacitance   (layouts that have them, most pins in one of them)"]
    for label, runs, _ in data:
        many = [[-min(0, min(x for x in r["setup"].values() if x is not None)) for r in runs], *([r["violations"][k] for r in runs] for k in ("max_slew", "max_cap"))]
        out.append(f"  {label + ' ' + runs[0]['rtl_tree'][:12]:22s}{sum(x > 0 for x in many[0]):6d} of {len(runs)}" + "".join(f"{sum(x > 0 for x in m):5d} ({max(m)})" for m in many[1:]))
    for label, runs, _ in data:
        if any(r["violations"]["max_cap"] for r in runs):
            pins = collections.Counter(p for r in runs for p in over_capacitance(WORK / r["name"]))
            out.append(f"  {label}: over the capacitance limit are " + ", ".join(f"{p} in {n}" for p, n in sorted(pins.items())))
    out += ["", "cells after synthesis that are not flops, in the order of the members (the same number: the same result with other names)"]
    out += [f"  {label + ' ' + runs[0]['rtl_tree'][:12]:22s}" + "".join(f"{logic_cells(WORK / r['name']):7d}" for r in runs) for label, runs, _ in data]
    out += ["", "standard cell area with tap and antenna cells (um^2)"] + [f"  {l + ' ' + r[0]['rtl_tree'][:12]:22s}{statistics.median(v['area']):8.0f}{min(v['area']):8.0f}{max(v['area']):8.0f}" for l, r, v in data]
    out += ["", "slowest path of every member at the slow corner"]
    for label, runs, _ in data:
        for r in runs:
            names = registers(WORK / r["name"])
            for w in ("r2r", max((k for k in r["period_limits"] if k != "r2r"), key=r["period_limits"].get)):
                p = r["worst"][f"{w} max"]
                out.append(f"  {r['name']:9s} {w:7s}{r['period_limits'][w]:6.2f} ns {p['cells']:3d} cells {p['buffers']:3d} buffers  "
                           f"{names.get(p['from'], p['from'])} -> {names.get(p['to'], p['to'])}")
    text = "\n".join(out) + "\n"
    print(text, end="")
    f = pathlib.Path(save or REPO / f"results/full/clusters_{period:g}ns.txt")
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text("# Written by scripts/harden.py compare. Percentages are changes of the clock frequency (medians).\n"
                 "# Post-route timing with extracted wires; 'ranges apart' is the condition of section 9.1 of docs/spec.md for a claim.\n" + text)


def name_pins(vcd, cells):
    """Gives the dump of the netlist's nets a second set of names. The power tool looks a signal up as
    instance/pin, so every pin gets an entry in the header with the code of the net it is on."""
    code, header, out = {}, [], vcd.with_suffix(".pins.vcd")
    with vcd.open() as f, out.open("w") as g:
        for line in f:
            if m := re.match(r"\$var wire 1 (\S+) (\S+) \$end", line):
                code[m.group(2).lstrip("\\")] = m.group(1)
            header.append(line)
            if "$enddefinitions" in line:
                break
        last = max(i for i, x in enumerate(header) if x.startswith("$var"))
        pins = [f"$scope module {inst} $end\n" + "".join(f"$var wire 1 {code[n]} {pin} $end\n" for pin, n in on) + "$upscope $end\n"
                for inst, (_, ports) in cells.items()
                if (on := [(pin, n) for pin, net in ports.items() if (n := net.strip().lstrip("\\")) in code])]
        g.writelines(header[:last + 1] + pins + header[last + 1:])
        shutil.copyfileobj(f, g)
    out.replace(vcd)


def power(name):
    """Activity-based power of a finished run. The window comes from scripts/gls.py."""
    d = WORK / name
    info, final = json.loads((d / "info.json").read_text()), d / "runs/run/final"
    vcd = d / "coremark.vcd"
    subprocess.run(["bash", REPO / "scripts/gls.sh", final / "nl/rvp_full_top.nl.v", "--activity", vcd, "--period", str(info["period"])], check=True)
    name_pins(vcd, netlist(d))
    lib = pathlib.Path(os.environ["PDK_ROOT"]) / "sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
    env = {"RVP_LIB": lib, "RVP_NETLIST": final / "nl/rvp_full_top.nl.v", "RVP_SPEF": final / "spef/nom/rvp_full_top.nom.spef",
           "RVP_SDC": d / "rvp_full_top.sdc", "RVP_VCD": vcd, "RVP_SCOPE": "tb_top/g_top/dut/u_netlist",
           "CLOCK_PERIOD": str(info["period"]), "_CURRENT_CORNER_NAME": "nom_tt_025C_1v80"}
    r = subprocess.run(["bash", REPO / "scripts/with-librelane.sh", f"sta -no_splash -exit '{d}/power.tcl'"],
                       env={**os.environ, **{k: str(v) for k, v in env.items()}}, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    (d / "power.log").write_text(r.stdout + r.stderr)
    # Tap and fill cells have no timing model, because there is nothing to time in them.
    odd = [x for x in re.findall(r"^(?:Error|Warning).*", r.stdout + r.stderr, re.M)
           if not re.search(r"module sky130_\w+_sc_hd__(tap|fill|decap)\w* not found", x)]
    n = {k: int(v) for k, v in re.findall(r"^(vcd|unannotated) +(\d+)", r.stdout, re.M)}
    if n and n.get("vcd", 0) < ANNOTATED * sum(n.values()):
        odd.append(f"only {n.get('vcd', 0)} of {sum(n.values())} pins have an activity from the simulation")
    if "=== end" not in r.stdout or odd:
        print(r.stdout[-3000:] + r.stderr[-1000:], *odd[:5], sep="\n")
        return 1
    text = "=== window\n" + vcd.with_suffix(".window").read_text() + r.stdout[r.stdout.index("=== annotation"):r.stdout.index("=== end")]
    (d / "power.txt").write_text(text)
    vcd.unlink()
    print(text)
    return 0


def pack(name, out):
    """The summary, the netlists, the last timing step, the last metrics and, of a full run, the final files."""
    d = WORK / name
    keep = [d / f for f in ("summary.json", "info.json", "config.json", "latency.tcl", "classes.tcl", "power.tcl", "rvp_full_top.sdc", "log.txt", "rtl")]
    if not json.loads((d / "info.json").read_text())["timing_only"]:
        keep.append(d / "runs/run/final")
    keep += [*(d / "runs/run").glob("*-yosys-synthesis/*.nl.v"), *step_dirs(d, "openroad-rcx")[-1:], *step_dirs(d, "openroad-stapostpnr")[-1:],
             *step_dirs(d, "openroad-fillinsertion")[-1:]]
    if last_state(d).parent not in keep:
        keep.append(last_state(d))
    with tarfile.open(out, "w:gz") as tar:
        for p in keep:
            if p.exists():
                tar.add(p, p.relative_to(WORK), filter=lambda t: None if re.search(r"/(sta\.log|[^/]*\.odb|\d+-openroad-stapostpnr/.*\.(sdf|lib))$", t.name) else t)
    print(f"{out}: {pathlib.Path(out).stat().st_size / 1e6:.0f} MB")


def parser():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("run")
    p.add_argument("name")
    p.add_argument("--period", type=float, required=True)
    p.add_argument("--util", type=float, required=True)
    p.add_argument("--density", type=float)
    p.add_argument("--rtl")
    p.add_argument("--latency")
    p.add_argument("--with", dest="more", choices=["timing"])
    p.add_argument("--set", nargs="*", default=[])
    p.add_argument("--btb", type=int, default=0, metavar="N")
    p.add_argument("--timing-only", action="store_true")
    p.add_argument("--variant", type=int, default=0)
    for name in ("show", "table", "cluster", "record"):
        sub.add_parser(name).add_argument("names", nargs="+")
    p = sub.add_parser("compare")
    p.add_argument("groups", nargs="+", metavar="LABEL=NAME,NAME...")
    p.add_argument("--save")
    sub.add_parser("depth").add_argument("versions", nargs="+", metavar="LABEL=COMMIT[+N]")
    p = sub.add_parser("path")
    p.add_argument("name")
    p.add_argument("corner", nargs="?", default="max_ss_100C_1v60", choices=CORNERS)
    p = sub.add_parser("pack")
    p.add_argument("name")
    p.add_argument("file")
    for name in ("power", "resume", "save"):
        p = sub.add_parser(name)
        p.add_argument("name")
    p.add_argument("--to", metavar="DIR")
    return ap


def main():
    args = parser().parse_args()
    if args.command == "power":
        return power(args.name)
    if args.command == "run":
        return finish(*prepare(args))
    if args.command == "path":
        paths(WORK / args.name, args.corner)
        return 0
    if args.command == "resume":
        return finish(WORK / args.name, json.loads((WORK / args.name / "info.json").read_text()))
    if args.command == "compare":
        return compare(args.groups, args.save)
    if args.command == "depth":
        depth(args.versions)
        return 0
    if args.command == "record":
        return record(args.names)
    if args.command == "save":
        return save(args.name, args.to)
    if args.command == "pack":
        return pack(args.name, args.file)
    if args.command == "cluster":
        cluster(args.names)
    elif args.command == "table":
        table(args.names)
    else:
        for n in args.names:
            d = WORK / n
            print(show(summarise(d, json.loads((d / "info.json").read_text()))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
