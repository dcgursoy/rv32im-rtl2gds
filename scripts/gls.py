#!/usr/bin/env python3
"""Gate-level simulation of the FULL macro (docs/spec.md section 9.1).

  gls.py NETLIST [--quick] [--coremark] [--save FILE]

NETLIST is the final netlist of a run of scripts/harden.py, or the name of the run. The testbench is
tb/tb_top.sv, unchanged; the device is a module rvp_full_top around the netlist, whose own top
module is renamed. A run with a branch target buffer is compared with the RTL that has one of the same size. Simulator: Icarus Verilog with the functional models of sky130_fd_sc_hd, in
which only flops have a delay (1 ns). Timing is not checked here; that is the job of the static
analysis.

A program passes if it reports success, no checker of the testbench complains (among them: no
request valid and no qualified output is ever unknown), and the trace of all output pins is that
of the RTL run of the same program with the same memory timing. Every program runs twice:

  defined    memory outside the program and the response fields that the core has to ignore are
             numbers. The traces have to be identical, every pin in every cycle
  unknown    the same are unknown (x). RTL turns an unknown into a number wherever it decides with
             it, gates pass it on. So the netlist may show x on the write enable, the strobes and the
             data of the data port where the RTL shows a number, in cycles without a data request
             and nowhere else. These cycles are counted

  smoke      a few directed tests; with --quick nothing else
  directed   every directed test of the macro, zero-wait and random memory timing
  rvtests    riscv-tests, zero-wait
  midreset   a reset in the middle of a run; afterwards the pins are those of a fresh run
  coremark   one iteration (--coremark), about 420,000 cycles

With --activity FILE --period NS nothing is compared: CoreMark runs at that clock period, and the
signals of the netlist are dumped for a window of cycles in the middle of the first iteration, for
the power estimate of scripts/harden.py.

Run through scripts/gls.sh.
"""
import argparse
import hashlib
import itertools
import json
import os
import pathlib
import re
import shutil
import sys
import time

import bench
import provenance
import sim

REPO = sim.REPO
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "gls"
CELLS = pathlib.Path(os.environ["PDK_ROOT"]) / "sky130A/libs.ref/sky130_fd_sc_hd/verilog"
SMOKE = ("h01_forward_mem", "h05_load_use", "h08_muldiv", "h15_exceptions", "h16_irq_top")
CONFIG = "full"            # that of the netlist: btb, btb4 if the run has a branch target buffer of 16 or 4 entries


def config_of(arg):
    """The configuration of scripts/sim.py for a run of scripts/harden.py or a netlist file in it. Any other file has no buffer."""
    run = pathlib.Path(str(pathlib.Path(arg).resolve()).split("/runs/run/", 1)[0])
    info = (run if run.is_dir() else pathlib.Path(os.environ["RVP_WORK"]) / "full" / arg) / "info.json"
    entries = json.loads(info.read_text()).get("btb", 0) if info.exists() else 0
    for config in ("full", "btb", "btb4"):
        if sim.params_of(config).get("BTB_ENTRIES", 0) == entries:
            return config
    raise SystemExit(f"gls.py: no configuration with {entries} entries")


def find_netlist(arg):
    p = pathlib.Path(arg)
    if p.is_file():
        return p
    found = sorted((pathlib.Path(os.environ["RVP_WORK"]) / "full" / arg / "runs/run/final/nl").glob("*.v"))
    if len(found) != 1:
        raise SystemExit(f"gls.py: no netlist file and no finished run: {arg}")
    return found[0]


def wrapper(netlist_text):
    """rvp_full_top with its parameters and ports, around the netlist. The netlist has fixed
    parameters, so the wrapper refuses any others."""
    text = (REPO / "rtl/rvp_full_top.sv").read_text(encoding="utf-8")
    params = text[text.index("#(") + 2:text.index(") (")]
    ports = text[text.index(") (") + 3:text.index("`ifdef RVP_RVFI")].rstrip().rstrip(",")
    ports = re.sub(r",(\s*(?://[^\n]*)?\s*)$", r"\1", ports)
    names = re.findall(r"(?:input|output)\s+logic\s+(?:\[.*?\]\s*)?(\w+)", ports)
    pins = re.search(r"^module rvp_full_top\w*\s*\((.*?)\);", netlist_text, re.M | re.S).group(1)
    if sorted(names) != sorted(p.strip() for p in pins.split(",")):
        raise SystemExit(f"gls.py: the ports of the netlist are not those of the RTL: {pins}")
    wanted = {"RV32E": "0", "EXT_M": "1", "FETCH_DEPTH": "3", "RF_RESET": "0", "BTB_ENTRIES": str(sim.params_of(CONFIG).get("BTB_ENTRIES", 0)), "RESET_PC": "32'h80000000"}
    check = " || ".join(f"({k} != {v})" for k, v in wanted.items())
    return (f"module rvp_full_top #({params}) ({ports}\n);\n  if ({check}) begin : g_params\n"
            '    $error("the netlist has other parameters");\n  end\n  rvp_full_top_netlist u_netlist (\n'
            + ",\n".join(f"    .{n}({n})" for n in names) + "\n  );\nendmodule\n")


WINDOW = "150000:5000"       # first cycle and length of the activity window


def same_instructions(hexfile, window):
    """The window for a core with a target buffer in which it retires the instructions that the core without one retires in the
    window given: it reaches them earlier. From the RTL, which has the same pins as the netlist in every cycle."""
    first, length = (int(x) for x in window.split(":"))
    exe = sim.build_sims([("verilator", c) for c in ("full", CONFIG)])
    cycles = {}
    for c in ("full", CONFIG):
        log = WORK / f"window.{c}.retire"
        r = sim.run("verilator", exe[("verilator", c)], hexfile, log.with_suffix(".log"), ["+mode=0", "+zeroram", "+timeout=2000000", f"+retire={log}"], 1, bench.SHORT)
        if not r.ok:
            raise SystemExit(f"gls.py: the run that looks for the window failed, see {log.with_suffix('.log')}")
        cycles[c] = [int(line.split()[0]) for line in log.read_text().splitlines()]
    inside = [i for i, c in enumerate(cycles["full"]) if first <= c < first + length]
    a, b = cycles[CONFIG][inside[0]], cycles[CONFIG][inside[-1]]
    return f"{a}:{b - a + 1}", f"the {len(inside)} instructions that retire from cycle {first} to {first + length - 1} without a target buffer"


def activity(netlist, out, period, window):
    """Dumps the window. The times of the dump are shifted to start at 0, because the power tool
    divides the number of transitions by the time of the last one."""
    h = bench.compile_program("coremark", CONFIG, "-O2", 1)
    window, what = (window or WINDOW, "") if window or CONFIG == "full" else same_instructions(h, WINDOW)
    first_cycle, length = (int(x) for x in window.split(":"))
    exe = build(netlist, ["-DRVP_DUMP"])
    raw = WORK / "raw.vcd"
    log = WORK / "activity.log"
    ok = sim.sh(["vvp", exe, f"+hex={h}", *h.with_suffix(".args").read_text().split(), "+seed=1", "+mode=0", "+zeroram", "+timeout=2000000",
                 f"+half={period / 2}", f"+vcd={raw}", f"+vcdfrom={first_cycle}", f"+vcdlen={length}"], log, timeout=20000)
    text = log.read_text()
    if not ok or f"TB window of {length} cycles dumped" not in text or re.search(r"TB FAIL|ERROR", text):
        raise SystemExit(f"gls.py: the activity run failed, see {log}")
    first = last = None
    with open(raw) as f, open(out, "w") as g:
        for line in f:
            if line[0] == "#":
                t = int(line[1:])
                first = t if first is None else first
                last = t
                line = f"#{t - first}\n"
            g.write(line)
    raw.unlink()
    text = f"cycles {first_cycle} to {first_cycle + length - 1} of CoreMark" + (f", {what}" if what else "")
    out.with_suffix(".window").write_text(text + "\n")
    print(f"activity: {text}, at {period} ns, {(last - first) / 1000:.1f} ns in the dump")
    return 0


def build(netlist, defines=()):
    """The gate-level simulator. The timescale stands on the command line, for the testbench has none."""
    out = WORK / "gates"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    text, n = re.subn(r"^module rvp_full_top\b", "module rvp_full_top_netlist", netlist.read_text(), flags=re.M)
    if n != 1:
        raise SystemExit("gls.py: the netlist has no top module rvp_full_top")
    (out / "netlist.v").write_text(text)
    (out / "wrapper.sv").write_text(wrapper(text))
    files = []
    for f in ["rtl/rvp_pkg.sv"] + [f"tb/{f}" for f in sim.TB]:
        shutil.copy(REPO / f, out)
        files.append(out / pathlib.Path(f).name)
    (out / "files.f").write_text("+timescale+1ns/1ps\n" + "\n".join(str(f) for f in [CELLS / "primitives.v", CELLS / "sky130_fd_sc_hd.v",
                                                                                       out / "netlist.v", out / "wrapper.sv", *files]) + "\n")
    params = {k: (f"32'h{v:08x}" if k == "RESET_PC" else str(v)) for k, v in sim.params_of(CONFIG).items()}
    exe = out / "sim.vvp"
    cmd = ["iverilog", "-g2012", "-DFUNCTIONAL", "-DUNIT_DELAY=#1", "-DRVP_ASSERT", *defines, "-s", "tb_top", "-o", exe]
    cmd += [f"-Ptb_top.{k}={v}" for k, v in params.items()] + ["-c", out / "files.f"]
    if not sim.sh(cmd, out / "build.log") or not exe.exists():
        raise SystemExit(f"gls.py: building the gate-level simulator failed, see {out}/build.log")
    return exe


COLUMNS = "imem_req_valid imem_req_addr dmem_req_valid dmem_req_addr dmem_req_we dmem_req_strb dmem_req_wdata".split()


def meaningless(rtl, gates):
    """True if two different lines of the traces differ only by an x of the gates in fields that say nothing."""
    a, b = rtl.split(), gates.split()
    if len(a) != len(COLUMNS) or len(b) != len(COLUMNS) or not a[2] == b[2] == "0" or a[:4] != b[:4]:
        return False
    return all(len(p) == len(q) and all(c == d or d in "xX" for c, d in zip(p, q)) for p, q in zip(a[4:], b[4:]))


def compare(exes, name, hexfile, plus, seed=3, reset_at=0, expected=None):
    """The same program on the RTL and on the gates; returns the gate-level Result."""
    traces, r = {}, None
    for kind in ("rtl", "gates"):
        t = traces[kind] = WORK / "runs" / f"{name.replace('/', '.')}.{kind}.pins"
        t.parent.mkdir(parents=True, exist_ok=True)
        extra = [f"+pintrace={t}"] + ([f"+midreset={reset_at}"] if reset_at and kind == "gates" else [])
        r = sim.run("iverilog", exes[kind], hexfile, t.with_suffix(".log"), plus + extra, seed, expected)
        if not r.ok:
            r.note = f"{kind}: {r.note}"
            return r
    lines = unknown = wrong = 0
    with open(traces["rtl"]) as f, open(traces["gates"]) as g:
        for a, b in itertools.zip_longest(f, g, fillvalue=""):
            lines += 1
            if a != b:
                if "+defined" not in plus and meaningless(a, b):
                    unknown += 1
                else:
                    wrong += 1
    if wrong or not lines:
        r.ok, r.note = False, f"the pins differ from the RTL in {wrong} of {lines} cycles"
    else:
        for t in traces.values():
            t.unlink()
    r.text = f"records={lines} unknown={unknown}"
    return r


def header(netlist):
    """What was simulated: the hash of the file and, for the layout of harden.py, the identity that its other results name."""
    text = ("# Written by scripts/gls.py: Icarus Verilog, functional sky130_fd_sc_hd models, no timing checks.\n"
            f"# git tree of rtl/: {provenance.rtl_tree()}; the netlist file has the sha256 {hashlib.sha256(netlist.read_bytes()).hexdigest()[:12]}")
    path = str(netlist.resolve())
    if "/runs/run/" in path:
        import harden
        d = pathlib.Path(path.split("/runs/run/", 1)[0])
        if harden.netlist_file(d).read_bytes() == netlist.read_bytes():
            text += f"\n# and is netlist {harden.netlist_hash(d)} of the layout {d.name}, which was made from rtl {json.loads((d / 'info.json').read_text())['rtl_tree']}"
    return text + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("netlist")
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--coremark", action="store_true")
    ap.add_argument("--save", type=pathlib.Path)
    ap.add_argument("--activity", type=pathlib.Path)
    ap.add_argument("--period", type=float)
    ap.add_argument("--window", help=f"first cycle:number of cycles; without it {WINDOW}, or the same instructions if the netlist has a target buffer")
    args = ap.parse_args()
    global CONFIG
    CONFIG = config_of(args.netlist)
    netlist, start = find_netlist(args.netlist), time.time()
    if args.activity:
        return activity(netlist, args.activity, args.period, args.window)
    head = header(netlist) if args.save else ""
    sim.RUN_TIMEOUT = 20000
    exes = {"rtl": sim.build_sim("iverilog", CONFIG, rvfi=False), "gates": build(netlist)}
    jobs = []

    def add(name, hexfile, plus, **kw):
        for kind, more in (("defined", ["+defined"]), ("unknown", []))[:kw.pop("kinds", 2)]:
            jobs.append((f"{name}/{kind}", lambda kind=kind, more=more: compare(exes, f"{name}/{kind}", hexfile, plus + more, **kw)))
    tests = [s for s in sorted((REPO / "sw/directed").glob("*.S")) if sim.applies(s, CONFIG) and sim.device_for(s, CONFIG) == CONFIG]
    for s in tests:
        if args.quick and s.stem not in SMOKE:
            continue
        h = sim.build_program(s, WORK / "programs", CONFIG)
        for mode in ("zero",) if args.quick else ("zero", "random"):
            add(f"directed/{s.stem}/{mode}", h, sim.MODES[mode][0][:1])
        if s.stem in SMOKE and not args.quick:
            for cycle in (57, 211, 402):
                add(f"midreset/{s.stem}/{cycle}", h, ["+mode=1"], reset_at=cycle)
    if not args.quick:
        for suite, src in sim.rvtests_sources():
            add(f"rvtests/{suite}-{src.stem}/zero", sim.rvtests_program(src, WORK / "programs" / f"{suite}-{src.stem}.elf"), ["+mode=0", "+timeout=300000"])
    if args.coremark:
        h = bench.compile_program("coremark", CONFIG, "-O2", 1)
        add("coremark/zero", h, ["+mode=0", "+zeroram", "+timeout=2000000"], expected=bench.SHORT, kinds=1)
    results = sim.run_all(jobs)
    lines = []
    total = lambda rs, key: sum(r.number(key) for r in rs if r.ok)
    for suite in dict.fromkeys(n.split("/")[0] for n, _ in jobs):
        rs = [r for r in results if r.name.startswith(suite + "/") and r.name.endswith("/defined")]
        lines.append(f"{suite}: {len(rs)} runs, {sum(not r.ok for r in rs)} failed, {total(rs, 'records')} cycles with the pins of the RTL")
    rs = [r for r in results if r.name.endswith("/unknown")]
    lines.append(f"the same with unknown values in the environment: {len(rs)} runs, {sum(not r.ok for r in rs)} failed, {total(rs, 'records')} cycles; "
                 f"in {total(rs, 'unknown')} of them, all without a data request, the write enable, strobes or data are unknown in the netlist only")
    bad = sum(not r.ok for r in results)
    text = "\n".join(lines) + "\n"
    print(text + f"gate level: {len(results)} runs, {bad} failed, {(time.time() - start) / 60:.0f} min")
    if args.save:
        args.save.write_text(head + text)
    return 1 if bad or not results else 0


if __name__ == "__main__":
    sys.exit(main())
