#!/usr/bin/env python3
"""Place and route of the FULL macro with LibreLane (docs/spec.md section 9.1).

  harden.py run NAME --period NS --util PCT [--density PCT] [--rtl DIR] [--latency FILE]
                     [--variant N] [--set KEY=VALUE...] [--timing-only]
  harden.py show NAME...            the summary of finished runs
  harden.py table NAME...           one line per run
  harden.py cluster NAME...         median and range of a noise cluster
  harden.py power NAME              power at the typical corner, with the activity of CoreMark on the
                                    final netlist of a full run

`run` copies the RTL and flow/full into $RVP_WORK/full/NAME and works there. It stops after the
post-route timing step and compares the clock insertion delay of every corner with the table the
constraints used (latency.tcl). If a corner is off by more than 50 ps, it writes the measured
values into the table of the run and repeats the timing step on the same layout, until they agree.
Then it runs the rest of the flow: IR drop, GDS, DRC twice, XOR, LVS and the checkers. With
--timing-only it leaves that out, and the run is labelled so.

--variant N builds an equivalent design for a noise cluster: the source files in another order and
the instances in the core under other names. The place and route of such a twin takes other decisions,
which shows how much of a difference between two designs is luck.

"Signoff clean" is the definition of section 9.1; everything that is missing or wrong is listed. The
exit status is 0 only for a clean run (with --timing-only: only if the timing part is clean).
Nothing is written into the repository. Run through scripts/harden.sh.
"""
import argparse
import hashlib
import json
import os
import pathlib
import random
import re
import shutil
import statistics
import subprocess
import sys
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "full"
SOURCES = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_core",
           "rvp_timer", "rvp_rst_sync", "rvp_sync2", "rvp_full_top"]
CORNERS = [f"{i}_{c}" for i in ("nom", "min", "max") for c in ("tt_025C_1v80", "ss_100C_1v60", "ff_n40C_1v95")]
STA = "OpenROAD.STAPostPNR"
TOLERANCE = 0.05            # ns between the latency table and the measured insertion delay
IO = 0.2                    # share of the period of each port, as in rvp_full_top.sdc
FILLER = ("fill", "tap", "decap", "diode")


def flow(d, args, log):
    """One LibreLane call in the run directory. Returns exit status, seconds and the memory of its
    largest process in MB."""
    cmd = f"cd '{d}' && librelane --pdk sky130A --hide-progress-bar --run-tag run {args} config.json"
    start = time.time()
    with open(d / log, "a") as f:
        f.write(f"$ {cmd}\n")
        f.flush()
        rc = subprocess.run(["/usr/bin/time", "-o", d / "time.txt", "-f", "%M", "bash", REPO / "scripts/with-librelane.sh", cmd],
                            stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL).returncode
    peak = (d / "time.txt").read_text().split()
    return rc, time.time() - start, int(peak[-1]) // 1024 if peak and peak[-1].isdigit() else 0


def step_dirs(d, name):
    """Directories of a step in the order the flow ran them."""
    found = [p for p in (d / "runs/run").glob(f"*-{name}") if re.match(r"\d+-", p.name)]
    return sorted(found, key=lambda p: int(p.name.split("-")[0]))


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
    """Worst slack, start, end and number of cells for each path class, setup and hold."""
    result = {}
    text = (sta / corner / "classes.rpt").read_text()
    for part in text.split("=== class ")[1:]:
        name, delay = part.split("\n", 1)[0].split()
        paths = []
        for p in part.split("Startpoint: ")[1:]:
            slack = re.search(r"(-?[\d.]+)\s+slack", p)
            end = re.search(r"Endpoint: (\S+)", p)
            cells = len(re.findall(r"\(sky130_fd_sc_hd__\w+\)", p.split("data arrival time")[0]))
            paths.append((float(slack.group(1)), p.split()[0], end.group(1), cells))
        result[(name, delay)] = min(paths) if paths else None
    return result


def netlist_hash(d):
    """Hash of the routed netlist, to tell the members of a noise cluster apart."""
    states = step_dirs(d, "openroad-stapostpnr")
    nl = json.loads((states[-1] / "state_out.json").read_text()).get("nl") if states else None
    return hashlib.sha256(pathlib.Path(nl).read_bytes()).hexdigest()[:12] if nl else "-"


def problems(m, sta, table, measured, timing_only, status):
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
        for key in ("max_slew", "max_cap", "max_fanout"):
            zero(f"design__{key}_violation__count__corner:{c}", f"{key} violations at {c}")
        # check_setup: the only inputs without a delay are the two asynchronous pads, which have a
        # false path instead; nothing else may be listed.
        text = (sta / c / "checks.rpt").read_text()
        setup = text[text.rindex("check_setup"):].split("\n", 2)[2]
        listed = [x.strip() for x in setup.splitlines() if re.match(r"\s{2,}\S", x)]
        warned = re.findall(r"^Warning: (.*)$", setup, re.M)
        other = [x for x in listed if x not in ("rst_ni", "irq_ext_i")]
        if other or any("no input delay" not in w and "missing" not in w for w in warned):
            bad.append(f"check_setup at {c}: {'; '.join(warned)}: {', '.join(other[:8])}")
        annotated = re.search(r"[Ff]ound (\d+) unannotated", text)
        if annotated is None or int(annotated.group(1)):
            bad.append(f"parasitics at {c}: {annotated.group(0) if annotated else 'no annotation report'}")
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
    last = sorted((p for p in (d / "runs/run").glob("*/state_out.json")), key=lambda p: int(p.parent.name.split("-")[0]))[-1]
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
    bad = problems(m, sta, table, measured, info["timing_only"], info["status"])
    result = dict(info, last_step=last.parent.name, netlist=netlist_hash(d), latency_table=table, latency_measured=measured,
                  period_limits=limits, headline_period=max(limits.values()),
                  worst={f"{n} {x}": {"corner": c, "slack": p[0], "from": p[1], "to": p[2], "cells": p[3]} for (n, x), (c, p) in worst.items()},
                  setup={c: m.get(f"timing__setup__ws__corner:{c}") for c in CORNERS},
                  hold={c: m.get(f"timing__hold__ws__corner:{c}") for c in CORNERS},
                  die=m.get("design__die__bbox"), core=m.get("design__core__bbox"), core_area=m.get("design__core__area"),
                  die_area=m.get("design__die__area"), utilisation=m.get("design__instance__utilization"), cells=cells,
                  power=m.get("power__total"), wirelength=m.get("route__wirelength"), problems=bad, clean=not bad)
    (d / "summary.json").write_text(json.dumps(result, indent=1) + "\n")
    return result


def show(r):
    out = [f"{r['name']}: period {r['period']} ns, utilisation {r['util']} %, "
           f"{'post-route timing only' if r['timing_only'] else 'full flow'}, rtl {r['rtl_tree']}, netlist {r['netlist']}"]
    out.append(f"  {r['seconds'] / 60:.0f} min, largest process {r['peak_mb']} MB, timing step run {r['sta_runs']} times")
    out.append(f"  core area {r['core_area']} um^2, die {r['die']}, utilisation reached {r['utilisation']}")
    for name, limit in r["period_limits"].items():
        w = r["worst"][f"{name} max"]
        out.append(f"  {name:6s} needs {limit:6.2f} ns ({1000 / limit:5.1f} MHz): slack {w['slack']:.3f} at {w['corner']}, "
                   f"{w['cells']} cells, {w['from']} -> {w['to']}")
    if "reset min" in r["worst"]:
        w = r["worst"]["reset min"]
        out.append(f"  worst removal slack {w['slack']:.3f} ns at {w['corner']}")
    hold = min((v, c) for c, v in r["hold"].items() if v is not None)
    out.append(f"  worst hold slack {hold[0]:.3f} ns at {hold[1]}")
    out.append("  CLEAN" if r["clean"] else "  NOT CLEAN\n" + "\n".join(f"    {b}" for b in r["problems"]))
    return "\n".join(out)


def make_variant(d, n):
    """An equivalent of the RTL in directory d; returns the order of its source files. The package
    has to stay first."""
    rng = random.Random(n)
    order = SOURCES[1:]
    rng.shuffle(order)
    prefix = "".join(rng.choice("abcdefghjkmnpqrstvwxyz") for _ in range(3))
    names = {m for s in SOURCES for m in re.findall(r"\bu_[a-z]\w*(?=\s*\()", (d / f"{s}.sv").read_text(encoding="utf-8"))}
    for s in SOURCES:
        f = d / f"{s}.sv"
        text = f.read_text(encoding="utf-8")
        for name in names:
            text = re.sub(rf"\b{name}\b", f"{prefix}_{name[2:]}", text)
        f.write_text(text, encoding="utf-8")
    return [SOURCES[0], *order]


def run(args):
    d = WORK / args.name
    if d.exists():
        raise SystemExit(f"harden.py: {d} exists; choose another name or delete it")
    (d / "rtl").mkdir(parents=True)
    rtl = pathlib.Path(args.rtl) if args.rtl else REPO / "rtl"
    for s in SOURCES:
        shutil.copy(rtl / f"{s}.sv", d / "rtl")
    sources = make_variant(d / "rtl", args.variant) if args.variant else SOURCES
    for f in (REPO / "flow/full").iterdir():
        shutil.copy(f, d)
    if args.latency:
        shutil.copy(args.latency, d / "latency.tcl")
    config = json.loads((d / "config.json").read_text())
    config.update({"VERILOG_FILES": [f"dir::rtl/{s}.sv" for s in sources], "CLOCK_PERIOD": args.period, "FP_CORE_UTIL": args.util})
    if args.density:
        config["PL_TARGET_DENSITY_PCT"] = args.density
    for item in args.set:
        key, value = item.split("=", 1)
        try:
            config[key] = json.loads(value)
        except json.JSONDecodeError:
            config[key] = value
    (d / "config.json").write_text(json.dumps(config, indent=2) + "\n")
    info = {"name": args.name, "period": args.period, "util": args.util, "settings": args.set, "variant": args.variant, "timing_only": args.timing_only,
            "rtl_tree": provenance.rtl_tree() if not args.rtl else str(rtl)}

    status, seconds, peak = flow(d, f"--to {STA}", "log.txt")
    runs = 1
    while status == 0 and runs < 5:
        table, measured = read_table(d / "latency.tcl"), insertion(step_dirs(d, "openroad-stapostpnr")[-1])
        if all(abs(table[c] - measured[c]) <= TOLERANCE for c in CORNERS):
            break
        write_table(d / "latency.tcl", measured, f"Run {args.name}, period {args.period} ns, utilisation {args.util} %.")
        before = step_dirs(d, "openroad-rcx")[-1] / "state_out.json"
        status, s, p = flow(d, f"--from {STA} --to {STA} --with-initial-state '{before}'", "log.txt")
        seconds, peak, runs = seconds + s, max(peak, p), runs + 1
    if status == 0 and not args.timing_only:
        status, s, p = flow(d, "--from OpenROAD.IRDropReport", "log.txt")
        seconds, peak = seconds + s, max(peak, p)
    info.update(status=status, seconds=round(seconds), peak_mb=peak, sta_runs=runs)
    (d / "info.json").write_text(json.dumps(info, indent=1) + "\n")
    if not step_dirs(d, "openroad-stapostpnr"):
        print(f"{args.name}: the flow stopped before the post-route timing step, exit status {status}, see {d}/log.txt")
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
        print(f"  {r['name']}: {w} {r['period_limits'][w]:.2f} ns, {p['cells']} cells, {p['from']} -> {p['to']}")


def power(name):
    """Activity-based power of a finished run. The window comes from scripts/gls.py."""
    d = WORK / name
    info, final = json.loads((d / "info.json").read_text()), d / "runs/run/final"
    vcd = d / "coremark.vcd"
    subprocess.run(["bash", REPO / "scripts/gls.sh", final / "nl/rvp_full_top.nl.v", "--activity", vcd, "--period", str(info["period"])], check=True)
    lib = pathlib.Path(os.environ["PDK_ROOT"]) / "sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
    env = {"RVP_LIB": lib, "RVP_NETLIST": final / "nl/rvp_full_top.nl.v", "RVP_SPEF": final / "spef/nom/rvp_full_top.nom.spef",
           "RVP_SDC": d / "rvp_full_top.sdc", "RVP_VCD": vcd, "RVP_SCOPE": "tb_top/g_top/dut/u_netlist",
           "CLOCK_PERIOD": str(info["period"]), "_CURRENT_CORNER_NAME": "nom_tt_025C_1v80"}
    r = subprocess.run(["bash", REPO / "scripts/with-librelane.sh", f"sta -no_splash -exit '{d}/power.tcl'"],
                       env={**os.environ, **{k: str(v) for k, v in env.items()}}, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    (d / "power.log").write_text(r.stdout + r.stderr)
    # Tap cells have no timing model, because there is nothing to time in them.
    odd = [x for x in re.findall(r"^(?:Error|Warning).*", r.stdout + r.stderr, re.M) if not re.search(r"module sky130_fd_sc_hd__tap\w+ not found", x)]
    if "=== end" not in r.stdout or odd:
        print(r.stdout[-3000:] + r.stderr[-1000:])
        return 1
    text = r.stdout[r.stdout.index("=== annotation"):r.stdout.index("=== end")]
    (d / "power.txt").write_text(text)
    vcd.unlink()
    print(text)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("run")
    p.add_argument("name")
    p.add_argument("--period", type=float, required=True)
    p.add_argument("--util", type=float, required=True)
    p.add_argument("--density", type=float)
    p.add_argument("--rtl")
    p.add_argument("--latency")
    p.add_argument("--set", nargs="*", default=[])
    p.add_argument("--timing-only", action="store_true")
    p.add_argument("--variant", type=int, default=0)
    for name in ("show", "table", "cluster"):
        sub.add_parser(name).add_argument("names", nargs="+")
    sub.add_parser("power").add_argument("name")
    args = ap.parse_args()
    if args.command == "power":
        return power(args.name)
    if args.command == "run":
        return run(args)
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
