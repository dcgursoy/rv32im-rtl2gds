#!/usr/bin/env python3
"""The caches and the AXI4 port around the FULL macro (docs/cache.md).

  cache.py lint                 every shape without a warning, and the parameter checks
  cache.py unit [--seeds A:B]   random traffic on the caches alone, in several shapes and bus timings
  cache.py programs             riscv-tests, the directed tests, compiled programs and FreeRTOS on
                                rvp_cached_top, in lockstep with Spike
  cache.py random [--seeds A:B] constrained-random programs in lockstep, every shape and bus timing
  cache.py pace                 two programs take exactly the cycles that results/cache/speed.txt has for them
  cache.py params               the default parameters, and another reset address and timer address
  cache.py quick                a short form of all of them; part of CI
  cache.py speed [--save]       benchmarks against slow memory, with and without the caches, and where the
                                cycles go; writes results/cache/speed.txt
  cache.py fpga --mhz F...      place and route with Vivado at these clocks, out of context; writes
                                results/cache/fpga.txt with --save
  cache.py sweep [--save]       the same programs with other sizes, ways and line lengths; writes
                                results/cache/shapes.txt
  cache.py predictor [--save]   the same programs with a branch target buffer in the core (docs/predictor.md);
                                writes results/predictor/caches.txt

programs and random take --btb N: the core then has a branch target buffer of N entries.

Run through scripts/cache.sh. Everything is written below $RVP_WORK/cache.
"""
import argparse
import concurrent.futures as cf
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys

import bench
import provenance
import sim

REPO, WORK = sim.REPO, pathlib.Path(os.environ["RVP_WORK"]) / "cache"
RTL_DIR = pathlib.Path(os.environ.get("RVP_CACHE_DIR") or REPO / "cache/rtl")       # a faulty copy, see faults
RESULTS = REPO / "results/cache"
JOBS = sim.JOBS
RTL = ["rvp_cache_ram.sv", "rvp_icache.sv", "rvp_dcache.sv", "rvp_axi_rd.sv", "rvp_axi_wr.sv", "rvp_cache_sys.sv"]


def shape(i_sets, i_ways, d_sets, d_ways, words):
    return dict(I_SETS=i_sets, I_WAYS=i_ways, D_SETS=d_sets, D_WAYS=d_ways, LINE_WORDS=words)


# The default, and small ones in which lines leave the caches all the time.
SHAPES = {
    "default": shape(64, 2, 64, 2, 8),
    "small":   shape(2, 2, 2, 2, 4),
    "direct":  shape(4, 1, 4, 1, 4),
    "mixed":   shape(2, 2, 8, 1, 8),
    "long":    shape(2, 1, 2, 2, 16),
    "short":   shape(4, 2, 2, 2, 2),
}
BTB = 0
# Timings of the bus memory (cache/tb/axi_mem.sv)
WBERR = ["+mode=1", "+wberr"]     # memory refuses lines
BUS = {"random": ["+mode=1"], "fast": ["+mode=0", "+lat=1"], "slow": ["+mode=0", "+lat=20"]}


def build(top, key, params, files, extra=(), lockstep=False):
    """Returns the simulator of a testbench of cache/tb. The one of an earlier run is used again if it was built from the same
    texts with the same command. Times would not do: RVP_CACHE_DIR can name a faulty copy that is older than the last build."""
    out = WORK / "build" / f"{top}_{key}"
    exe = out / "sim"
    deps = files + [REPO / "cache/tb/cache_monitor.svh", REPO / "tb/lockstep.cc"]
    cmd = ["verilator", "--binary", "--timing", "--assert", "-DRVP_ASSERT", "-Wno-fatal", "-Werror-USERERROR", "-O3", "--x-assign", "unique",
           "--x-initial", "unique", "-Isrc", "--top-module", top, "-Mdir", "obj", "-o", exe, "-j", "2", *extra]
    cmd += [f"-G{k}={v}" for k, v in params.items()] + [f"src/{f.name}" for f in files]
    if lockstep:
        flags = subprocess.run(["pkg-config", "--cflags", "--libs", "riscv-riscv", "riscv-disasm", "riscv-fesvr"],
                               env={**os.environ, "PKG_CONFIG_PATH": f"{sim.SPIKE}/lib/pkgconfig"}, capture_output=True, text=True, check=True).stdout.split()
        cflags = [f for f in flags if f.startswith(("-I", "-D", "-std"))] + [f"-I{sim.SPIKE}/include/softfloat", "-std=c++20"]
        cmd += ["-CFLAGS", " ".join(cflags), "-LDFLAGS", " ".join(f for f in flags if f not in cflags), out / "src/lockstep.cc"]
    made = "\n".join([str(c) for c in cmd] + [hashlib.sha256(f.read_bytes()).hexdigest() + " " + f.name for f in deps])
    if exe.exists() and (out / "made_from.txt").exists() and (out / "made_from.txt").read_text() == made:
        return exe
    shutil.rmtree(out, ignore_errors=True)
    (out / "src").mkdir(parents=True)
    for f in deps:
        shutil.copy(f, out / "src" / f.name)
    if not sim.sh(cmd, out / "build.log", cwd=out) or not exe.exists():
        raise SystemExit(f"cache.py: building {top} {key} failed, see {out}/build.log")
    if any((out / "src" / f.name).read_bytes() != f.read_bytes() for f in deps):
        raise SystemExit(f"cache.py: a source of {top} {key} changed while it was built")
    (out / "made_from.txt").write_text(made)
    return exe


def build_unit(name):
    files = [RTL_DIR / f for f in RTL] + [REPO / "tb/bus_checker.sv"] + [REPO / "cache/tb" / f for f in ("axi_checker.sv", "axi_mem.sv", "once_checker.sv", "cache_tb.sv")]
    return build("cache_tb", name, SHAPES[name], files)


def build_system(name, params=None, btb=None):
    """btb: entries of the branch target buffer of the core, by default what --btb says."""
    btb = BTB if btb is None else btb
    files = ([sim.RTL_DIR / f for f in sim.RTL] + [RTL_DIR / f for f in RTL + ["rvp_cached_top.sv"]] +
             [REPO / "tb/bus_checker.sv"] + [REPO / "cache/tb" / f for f in ("axi_checker.sv", "axi_mem.sv", "once_checker.sv", "tb_cached.sv")] +
             [REPO / "tb" / f for f in sim.TB_VERILATOR])
    return build("tb_cached", name + (f"_btb{btb}" if btb else ""), {**(params or SHAPES[name]), **({"BTB_ENTRIES": btb} if btb else {})}, files,
                 ["-DRVP_RVFI"], lockstep=True)


def build_all(fn, names):
    with cf.ThreadPoolExecutor(max(1, JOBS // 2)) as pool:
        return dict(zip(names, pool.map(fn, names)))


# --- The caches alone -------------------------------------------------------------------------------
def unit_run(exe, log, seed, plus, ops):
    log.parent.mkdir(parents=True, exist_ok=True)
    ended = sim.sh([exe, "+verilator+rand+reset+2", f"+verilator+seed+{seed}", f"+seed={seed}", f"+ops={ops}", "+names", *plus], log, timeout=900)
    text = log.read_text(errors="replace")
    m = re.search(r"^UNIT PASS (\d+) loads, (\d+) stores, (\d+) fetches", text, re.M)
    bad = re.search(r"^(CACHE FAIL|MONITOR).*|.*Assertion failed.*", text, re.M)
    ok = ended and m is not None and bad is None
    r = sim.Result("", ok, m.group(0) if ok else (bad.group(0)[:150] if bad else "no verdict"), log, text, 0)
    r.accesses = sum(int(x) for x in m.groups()) if m else 0
    return r


def unit(args, ops=20000, together=False):
    seeds = sim.seed_range(args.seeds or "1:9")
    names = args.shapes or list(SHAPES)
    exes = build_all(build_unit, names)
    jobs = []
    for n in names:
        for bus, plus in {**BUS, "wberr": WBERR}.items():
            for s in seeds if bus == "random" else seeds[:max(1, len(seeds) // 4)]:
                jobs.append((f"{n}/{bus}/{s}", lambda n=n, b=bus, s=s, p=plus: unit_run(exes[n], WORK / "unit" / f"{n}.{b}.{s}.log", s, p, ops)))
    results = sim.run_all(jobs)
    # Every shape has to meet every situation: a small one says nothing about the default one.
    met, never = {}, set()
    for n in names:
        here = {}
        for r in results:
            for i, count, what in re.findall(r"^SITUATION (\d+) (\d+) (.*)", r.text, re.M) if r.name.startswith(n + "/") else ():
                here[int(i), what] = here.get((int(i), what), 0) + int(count)
        for (i, what), count in sorted(here.items()):
            met[i, what] = met.get((i, what), 0) + count
            if count == 0 and not together:
                print(f"SITUATION never met: {what} (shape {n})")
                never.add(i)
    for (i, what), count in sorted(met.items()):
        if count == 0 and together:
            print(f"SITUATION never met: {what}")
            never.add(i)
    failed = sum(not r.ok for r in results)
    line = (f"caches alone: {len(results)} runs in {len(names)} shapes, {failed} failed, {sum(r.accesses for r in results)} accesses, "
            f"{len(met) - len(never)} of {len(met)} situations met" + ("" if together else " in every shape"))
    print(line)
    args.lines = [line] + [f"  {n:9d}  {what}" for (i, what), n in sorted(met.items())]
    return 1 if failed or never or not met else 0


# --- Programs on the core with its caches -----------------------------------------------------------
def run(exe, hexfile, log, plus, seed=1, expected=None):
    return sim.run("verilator", exe, hexfile, log, plus, seed, expected)


def programs(args, only=None):
    """riscv-tests, the directed tests that run on rvp_full_top, and compiled programs."""
    names, core = args.shapes or ["default", "small"], "btb" if BTB else "full"
    exes = build_all(build_system, names)
    jobs, out = [], WORK / "programs"
    timings = [("random", BUS["random"], 3), ("slow", BUS["slow"], 1)]
    wanted = lambda name: not only or re.search(only, name)

    def rvtest(suite, src):
        hexfile = sim.rvtests_program(src, out / f"{suite}-{src.stem}.elf")
        if hexfile is None:
            raise SystemExit(f"cache.py: {src} did not assemble")
        return f"{suite}/{src.stem}", hexfile, ["+nolockstep"] if src.stem in sim.RVTESTS_ALONE else [], None

    def directed(src):
        return f"directed/{src.stem}", sim.build_program(src, out / "directed", "full"), sim.lockstep_args(src), None

    def compiled(name):
        n = {"coremark": 1, "dhrystone": 200}.get(name, 0)
        check = {"coremark": bench.coremark_ok, "dhrystone": lambda t: bench.dhrystone_ok(t, 200)}.get(name)
        return f"compiled/{name}", bench.compile_program(name, "full", "-O2", n), ["+zeroram", "+timeout=200000000"], check

    def kernel_test():
        import freertos
        said = freertos.PROGRAMS["kernel_test"]
        return "freertos/kernel_test", freertos.program("kernel_test", freertos.QUICK_HZ), ["+timeout=400000000"], lambda t: said in freertos.without_checker(t)

    todo = [(rvtest, (suite, src)) for suite, src in sim.rvtests_sources() if wanted(f"{suite}/{src.stem}")]
    todo += [(directed, (src,)) for src in sorted((REPO / "sw/directed").glob("*.S"))
             if wanted(f"directed/{src.stem}") and sim.applies(src, core) and sim.device_for(src, core) == core]
    todo += [(compiled, (name,)) for name in ["coremark", "dhrystone"] + bench.SMALL if wanted(f"compiled/{name}")]
    if wanted("freertos/kernel_test"):
        todo.append((kernel_test, ()))
    with cf.ThreadPoolExecutor(JOBS) as pool:
        tests = list(pool.map(lambda t: t[0](*t[1]), todo))
    print(f"programs: {len(tests)} built", flush=True)
    for shape_name in names:
        for name, hexfile, extra, check in tests:
            # With caches of a few words a task switch takes up to 2,400 cycles, half a tick, and the program refuses to run.
            if name.startswith("freertos/") and shape_name != "default":
                continue
            # How often the monitor looks at all lines: that takes long, for the long programs too long.
            long = name.startswith(("freertos/", "compiled/"))
            look = "+mon=997" if long else "+mon=1" if shape_name != "default" else "+mon=50"
            for timing, plus, seed in timings:
                def one(exe=exes[shape_name], h=hexfile, plus=plus + extra + [look], seed=seed, check=check, name=name,
                        log=out / shape_name / f"{name.replace('/', '-')}.{timing}.log"):
                    r = run(exe, h, log, plus, seed, bench.SHORT if name == "compiled/coremark" else None)
                    if r.ok and check and not check(r.text):
                        r.ok, r.note = False, "wrong result"
                    return r
                jobs.append((f"{shape_name}/{name}/{timing}", one))
    results = sim.run_all(jobs)
    args.lines = [f"programs on {', '.join(names)}: {len(results)} runs, {sum(not r.ok for r in results)} failed, "
                  f"{sum(r.number('records') for r in results)} instructions compared with Spike"]
    return sim.summary("cached_programs", results)


def random_programs(args):
    seeds = sim.seed_range(args.seeds or "1:41")
    names = args.shapes or list(SHAPES)
    exes = build_all(build_system, names)

    def one(seed):
        hexfile = sim.random_program(seed, "full", WORK / "random")
        total, bad = {"records": 0, "traps": 0, "interrupts": 0}, None
        for n in names:
            for i, (bus, plus) in enumerate(BUS.items()):
                r = run(exes[n], hexfile, WORK / "random" / f"r{seed}.{n}.{bus}.log", plus + ["+irqrand", "+mon=11"], seed * 8 + i + 1)
                if not r.ok:
                    r.note = f"{n}, {bus} bus: {r.note}"
                    return r
                for k in total:
                    total[k] += r.number(k)
                r.log.unlink()
        for f in (WORK / "random").glob(f"r{seed}.*"):
            f.unlink()
        r.text = " ".join(f"{k}={v}" for k, v in total.items())
        r.note = f"{len(names) * len(BUS)} runs, {total['records']} instructions"
        return r

    def refused(n):
        """The first line that goes back to memory is refused: the pin wb_err_o has to say so, and the run ends there."""
        return run(exes[n], first, WORK / "random" / f"wberr.{n}.log", WBERR + ["+mon=11"], seeds.start)

    print(f"random: seeds {seeds.start} to {seeds.stop - 1}, {len(BUS)} bus timings on {', '.join(names)}")
    results = sim.run_all([(f"seed{s}", lambda s=s: one(s)) for s in seeds])
    first = sim.random_program(seeds.start, "full", WORK / "random")        # one file for all shapes
    pins = sim.run_all([(f"wberr/{n}", lambda n=n: refused(n)) for n in names])
    print(f"wb_err_o: {len(pins)} runs with a refused line, {sum(not r.ok for r in pins)} failed")
    args.lines = [f"random programs: {len(results)} programs, {len(names) * len(BUS)} runs each, {sum(not r.ok for r in results)} failed, "
                  f"{sum(r.number('records') for r in results)} instructions compared with Spike, {sum(r.number('traps') for r in results)} exceptions, "
                  f"{sum(r.number('interrupts') for r in results)} interrupts"]
    return sim.summary("cached_random", results) | any(not r.ok for r in pins)


def lint(args):
    files = [sim.RTL_DIR / f for f in sim.RTL] + [RTL_DIR / f for f in RTL + ["rvp_cached_top.sv"]]
    out = WORK / "lint"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    base = ["verilator", "--lint-only", "-Wall", "-Werror-USERERROR", "--top-module", "rvp_cached_top"]
    # The trace port ends at rvp_full_top, whose outputs the testbench reads there: empty pins in that build only.
    builds = {"plain": [], "rvfi": ["-DRVP_RVFI", "-Wno-PINCONNECTEMPTY"], "assert": ["-DRVP_ASSERT", "-Wno-SYNCASYNCNET"]}
    jobs = {f"{n}-{b}": (base + d + [f"-G{k}={v}" for k, v in SHAPES[n].items()] + files, None) for n in SHAPES for b, d in builds.items()}
    for name, param, text in (("ways", "I_WAYS=3", "WAYS must be"), ("sets", "D_SETS=6", "SETS must be"), ("sets1", "I_SETS=1", "SETS must be"),
                              ("line", "LINE_WORDS=32", "LINE_WORDS must be"), ("dways", "D_WAYS=0", "WAYS must be"), ("dline", "LINE_WORDS=3", "LINE_WORDS must be")):
        jobs[f"bad-{name}"] = (base + ["-Wno-fatal", f"-G{param}"] + files, text)

    for n in SHAPES:
        jobs[f"{n}-iverilog"] = (["iverilog", "-g2012", "-Wall", "-DRVP_RVFI", "-DRVP_ASSERT", "-s", "rvp_cached_top", "-o", "/dev/null"] +
                                 [f"-Prvp_cached_top.{k}={v}" for k, v in SHAPES[n].items()] + files, None)

    def one(name):
        cmd, reject = jobs[name]
        ok = sim.sh(cmd, out / f"{name}.log", cwd=out)
        text = (out / f"{name}.log").read_text()
        if cmd[0] == "iverilog":
            return ok and all("constant selects in always_* processes" in line for line in text.splitlines()[1:])
        return (not ok and reject in text) if reject else (ok and "%Warning" not in text)
    with cf.ThreadPoolExecutor(JOBS) as pool:
        results = dict(zip(jobs, pool.map(one, jobs)))
    bad = [n for n, ok in results.items() if not ok]
    print(f"lint of the caches: {len(results)} runs, " + (f"FAILED: {' '.join(bad)} (logs in {out})" if bad else "all clean"))
    return 1 if bad else 0


# --- What the caches cost and bring -----------------------------------------------------------------
LATENCIES = [1, 5, 10, 20, 50, 100]
SPEED = {"coremark": 3, "dhrystone": 500, "qsort": 0, "rsort": 0, "memcpy": 0}      # iterations of the two benchmarks
FIXED = 20                      # the latency of the detailed account and of the sweep
LIMIT = ["+zeroram", "+nolockstep", "+timeout=400000000"]


def speed_programs():
    return {n: bench.compile_program(n, "full", bench.TUNED, k) for n, k in SPEED.items()}


def measure(exe, name, hexfile, log, plus):
    """One run; .cycles are those of the timed section, of the whole program if it has none."""
    r = run(exe, hexfile, log, plus + LIMIT, 1, bench.SHORT if name == "coremark" else None)
    n = SPEED[name]
    ticks = {"coremark": r"Total ticks\s*: (\d+)", "dhrystone": r"Microseconds for one run through Dhrystone:\s*([\d.]+)"}.get(name)
    m = re.search(ticks, r.text) if ticks else None
    if r.ok and ((ticks and not m) or not {"coremark": bench.coremark_ok, "dhrystone": lambda t: bench.dhrystone_ok(t, n)}.get(name, lambda t: True)(r.text)):
        r.ok, r.note = False, "wrong result"
    r.cycles = r.number("cycles") if not m else float(m.group(1)) * (n if name == "dhrystone" else 1)
    r.stats = {k: int(v) for line in re.findall(r"^STATS (.*)", r.text, re.M) for k, v in re.findall(r"(\w+)=(\d+)", line)}
    return r


def score_of(name, cycles):
    n = SPEED[name]
    return {"coremark": f"{1e6 * n / cycles:.3f} CoreMark/MHz", "dhrystone": f"{1e6 * n / (1757 * cycles):.3f} DMIPS/MHz"}.get(name, "") if n else ""


def trees(*paths):
    return "# git ids of the sources: " + ", ".join(f"{p} {provenance.tree(p)}" for p in paths)


def header(what):
    """Written into the results of the simulations; to be called before the sources are read."""
    gcc = subprocess.run([sim.PREFIX + "gcc", "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    return ["# Written by scripts/cache.py. " + what, "# Simulated in Verilator, not measured on silicon; the CoreMark figures are not certified by EEMBC.",
            f"# Compiler: {gcc}, {bench.TUNED}", trees("rtl", "cache/rtl", "cache/tb")]


def save(args, name, head, lines, bad):
    print("\n".join(lines))
    if bad:
        print(f"{bad} runs failed, nothing saved")
    elif args.save and trees(*re.findall(r"(\S+) [0-9a-f]{12}", head[-1])) != head[-1]:
        print("a source changed during the runs, nothing saved")
        return 1
    elif args.save:
        RESULTS.mkdir(parents=True, exist_ok=True)
        (RESULTS / name).write_text("\n".join(head + lines) + "\n")
    return int(bad > 0)


def account(name, r):
    """Where the cycles of a run went, from the counters of tb_cached.sv."""
    s = r.stats
    per = lambda n: 1000 * n / s["instructions"]
    share = lambda n: f"{100 * n / s['cycles']:.1f} %"
    lines = [f"  {name}: {s['cycles']} cycles, {s['instructions']} instructions, CPI {s['cycles'] / s['instructions']:.3f}",
             f"    instruction misses {s['imiss']} ({per(s['imiss']):.2f} per 1000 instructions); a fetch waits in {share(s['iwait'])} of the cycles, "
             f"{share(s['iclean'])} for the answer to clean",
             f"    load misses {s['lmiss']} ({per(s['lmiss']):.2f}), store misses {s['smiss']} ({per(s['smiss']):.2f}), write-backs {s['wb']}, "
             f"first stores to a clean line {s['first']}, uncached {s['dunc']}",
             f"    the core waits for data in {share(s['dwait'])} of the cycles; a request waits for the rest of a line in {share(s['drest'])}, a miss for "
             f"the write unit in {share(s['dbusy'])}"]
    return lines


def speed(args):
    head = header("CoreMark, Dhrystone and small programs on FULL against slow memory, with and without the caches.")
    exe, base = build_system("default"), sim.build_sim("verilator", "full")
    images, out, jobs = speed_programs(), WORK / "speed", []
    for n, h in images.items():
        jobs.append((f"{n}/ideal", lambda n=n, h=h: measure(base, n, h, out / f"{n}.ideal.log", ["+mode=0"])))
        for lat in LATENCIES:
            jobs.append((f"{n}/none/{lat}", lambda n=n, h=h, lat=lat: measure(base, n, h, out / f"{n}.none.{lat}.log", ["+mode=3", "+rdy=0", f"+rsp={lat}"])))
            jobs.append((f"{n}/caches/{lat}", lambda n=n, h=h, lat=lat: measure(exe, n, h, out / f"{n}.caches.{lat}.log",
                                                                              ["+mode=0", f"+lat={lat}", "+stats", "+mon=1000000"])))
    jobs.sort(key=lambda j: -int(j[0].split("/")[-1]) if j[0][-1].isdigit() else 0)       # the long ones first
    res = {r.name: r for r in sim.run_all(jobs)}
    s = SHAPES["default"]
    lines = ["Two caches of " + f"{s['I_SETS'] * s['I_WAYS'] * s['LINE_WORDS'] * 4 // 1024} KiB, {s['I_WAYS']} ways, lines of {s['LINE_WORDS'] * 4} bytes, one 32-bit AXI4 port.",
             "Latency: cycles from the address on the bus to the first beat; then one beat per cycle. Without caches each port of the",
             "core has a memory of its own with that latency, which takes a new request in every cycle and has no bus in front of it.",
             "The caches start empty. Cycles of the timed section; of the whole program for the last three.", ""]
    for n in images:
        ideal = res[f"{n}/ideal"]
        lines += [f"{n}{f', {SPEED[n]} iterations' if SPEED[n] else ''}: {ideal.cycles:.0f} cycles with one-cycle memories {score_of(n, ideal.cycles)}".rstrip(),
                  "  latency   without caches     with caches   faster by   slowdown to one-cycle memories"]
        for lat in LATENCIES:
            a, b = res[f"{n}/none/{lat}"], res[f"{n}/caches/{lat}"]
            lines.append(f"  {lat:7d}   {a.cycles:14.0f}  {b.cycles:14.0f}   {a.cycles / b.cycles:8.2f}x   {b.cycles / ideal.cycles:8.3f}x   {score_of(n, b.cycles)}".rstrip())
    lines += ["", f"Where the cycles go at a latency of {FIXED}:"]
    for n in images:
        lines += account(n, res[f"{n}/caches/{FIXED}"])
    return save(args, "speed.txt", head, lines, sum(not r.ok for r in res.values()))


def predictor(args):
    """The same programs with a branch target buffer in the core (docs/predictor.md), without and with caches."""
    entries, latencies = args.btb or 16, [1, 5, 20, 100]
    head = header(f"The programs of results/cache/speed.txt with a branch target buffer of {entries} entries in the core.")
    base = {b: sim.build_sim("verilator", {0: "full", 16: "btb", 4: "btb4"}[b]) for b in (0, entries)}
    exe = {b: build_system("default", btb=b) for b in (0, entries)}
    images, out, jobs = speed_programs(), WORK / "predictor", []
    for n, h in images.items():
        for b in (0, entries):
            jobs.append((f"{n}/{b}/ideal", lambda n=n, h=h, b=b: measure(base[b], n, h, out / f"{n}.{b}.ideal.log", ["+mode=0"])))
            jobs += [(f"{n}/{b}/{lat}", lambda n=n, h=h, b=b, lat=lat: measure(exe[b], n, h, out / f"{n}.{b}.{lat}.log", ["+mode=0", f"+lat={lat}", "+stats", "+mon=1000000"]))
                     for lat in latencies]
    res = {r.name: r for r in sim.run_all(jobs)}
    lines = ["Cycles without the buffer / with it. \"one cycle\": the core alone with one-cycle memories. The other columns: both caches of 4 KiB, and the",
             "latency of the memory behind them. Second line of a program: instruction cache misses without and with the buffer.", "",
             f"{'':12}{'one cycle':>28}" + "".join(f"{f'latency {lat}':>28}" for lat in latencies)]
    for n in images:
        cell = lambda t: (res[f"{n}/0/{t}"].cycles, res[f"{n}/{entries}/{t}"].cycles)
        lines.append(f"{n:12}" + "".join(f"{a:.0f}/{b:.0f} {a / b:6.3f}".rjust(28) for a, b in map(cell, ["ideal", *latencies])))
        lines.append(f"{'':12}{'':28}" + "".join(f"{res[f'{n}/0/{lat}'].stats['imiss']}/{res[f'{n}/{entries}/{lat}'].stats['imiss']}".rjust(21).ljust(28) for lat in latencies))
    return save(args, "../predictor/caches.txt", head, lines, sum(not r.ok for r in res.values()))


def sweep(args):
    head = header(f"The programs of speed.txt with other shapes of the caches, at a latency of {FIXED}.")
    shapes = {f"{k} KiB, {w} way{'s' if w > 1 else ''}, {4 * line} bytes": shape(*[k * 1024 // (4 * line * w), w] * 2, line)
              for k, w, line in [(1, 2, 8), (2, 2, 8), (4, 1, 8), (4, 2, 4), (4, 2, 8), (4, 2, 16), (8, 2, 8)]}
    keys = {n: "sweep_" + re.sub(r"\W+", "", n) for n in shapes}
    exes = build_all(lambda n: build_system(keys[n], shapes[n]), list(shapes))
    images = speed_programs()
    jobs = [(f"{n}/{p}", lambda n=n, p=p: measure(exes[n], p, images[p], WORK / "sweep" / f"{keys[n]}.{p}.log",
                                                 ["+mode=0", f"+lat={FIXED}", "+stats", "+mon=1000000"])) for n in shapes for p in images]
    res = {r.name: r for r in sim.run_all(jobs)}
    lines = ["Each cache has the size given. Cycles, and misses per 1000 instructions of the instruction and of the data cache.", "",
             f"{'':24}" + "".join(f"{p:>26}" for p in images)]
    for n in shapes:
        cells = []
        for p in images:
            r = res[f"{n}/{p}"]
            k = r.stats["instructions"] / 1000
            cells.append(f"{r.cycles:.0f} {r.stats['imiss'] / k:6.2f} {(r.stats['lmiss'] + r.stats['smiss']) / k:6.2f}")
        lines.append(f"{n:24}" + "".join(f"{c:>26}" for c in cells))
    return save(args, "shapes.txt", head, lines, sum(not r.ok for r in res.values()))


def pace(args):
    """Two programs that miss a lot have to take exactly the cycles that speed.txt has for them. Nothing else notices time that is lost
    behind a miss. After a change that is meant to alter the pace, record it again: speed --save."""
    text = (RESULTS / "speed.txt").read_text()
    names, exe = ["qsort", "rsort"], build_system("default")
    images = {n: bench.compile_program(n, "full", bench.TUNED, SPEED[n]) for n in names}

    def one(n):
        r = measure(exe, n, images[n], WORK / "pace" / f"{n}.log", ["+mode=0", f"+lat={FIXED}", "+mon=1000000"])
        want = int(re.search(rf"^{n}: .*\n.*\n(?: .*\n)*? +{FIXED} +\d+ +(\d+) ", text, re.M)[1])
        if r.ok and r.cycles != want:
            r.ok, r.note = False, f"{r.cycles:.0f} cycles, {want} in results/cache/speed.txt"
        return r
    results = sim.run_all([(n, lambda n=n: one(n)) for n in names])
    for r in results:
        print(f"{r.name}: {r.cycles:.0f} cycles at a latency of {FIXED}, " + ("as recorded" if r.ok else "FAILED"))
    print(f"cached_pace: {len(results)} runs, {sum(not r.ok for r in results)} failed")
    return int(any(not r.ok for r in results))


def params(args):
    """What the other runs leave out about the parameters of rvp_cached_top: that the shape without any is the one called default here,
    and that RESET_PC and TIMER_BASE arrive at the core. The timer test runs from the uncached half, with the timer at another address."""
    out = WORK / "params"
    out.mkdir(parents=True, exist_ok=True)
    timer, name = 0x7DFF0000, "default_moved"               # every bit of the region but bit 31 is another one than usual

    def defaults(module):
        text = (RTL_DIR / f"{module}.sv").read_text()
        got = {k: int(v) for k, v in re.findall(r"parameter int unsigned (\w+)\s*= (\d+)", text)}
        wrong = [f"{k} is {got.get(k)}, not {v}" for k, v in SHAPES["default"].items() if got.get(k) != v]
        (out / f"{module}.log").write_text("\n".join(wrong))
        return sim.Result("", not wrong, "; ".join(wrong), out / f"{module}.log", "", 0)

    def moved():
        sim.CONFIGS["full_low"] = {**sim.CONFIGS["full"], "RESET_PC": 0}
        common = (REPO / "sw/common/trap.h").read_text()
        text = re.sub(r"(#define TIMER\s+)0x02000000", rf"\g<1>0x{timer:08x}", common)
        assert text != common
        (out / "include").mkdir(exist_ok=True)
        (out / "include/trap.h").write_text(text)
        hexfile = sim.build_program(REPO / "sw/directed/h16_irq_top.S", out, "full_low", ["-I", out / "include"])
        exe = build_system(name, {**SHAPES["default"], "RESET_PC": "32'h0", "TIMER_BASE": f"32'h{timer:x}"})
        return run(exe, hexfile, out / "moved.log", BUS["random"] + ["+nolockstep", "+mon=50"], 3)
    results = sim.run_all([("defaults/rvp_cached_top", lambda: defaults("rvp_cached_top")), ("defaults/rvp_cache_sys", lambda: defaults("rvp_cache_sys")),
                           ("moved/h16_irq_top", moved)])
    print(f"cached_params: {len(results)} runs, {sum(not r.ok for r in results)} failed")
    return int(any(not r.ok for r in results))


def fpga_builds(args):
    """rvp_cached_top on the part of the FPGA system (fpga/README.md), without pins and board."""
    import fpga
    head = ["# Written by scripts/cache.py. rvp_cached_top placed and routed by Vivado, out of context, once at each clock.",
            trees("rtl", "cache/rtl", "cache/fpga.tcl")]

    def one(mhz):
        out = fpga.vivado_work().parent / "rvp-cache" / f"{WORK.parent.name}_{mhz:g}"
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir(parents=True)
        ok = sim.sh(fpga.vivado("vivado", "-mode", "batch", "-nojournal", "-log", "vivado.log", "-source", fpga.place(REPO / "cache/fpga.tcl"),
                                "-tclargs", "period", f"{1000 / mhz:.3f}", "out", fpga.place(out), "cache", fpga.place(RTL_DIR)), out / "console.log", timeout=7200, cwd=out)
        log = (out / "console.log").read_text(errors="replace")
        if "Abnormal program termination" in log:                  # Vivado itself crashed, which says nothing about the design
            print(f"{mhz:g} MHz: Vivado crashed, see {out}/console.log", flush=True)
            return {"mhz": mhz, "crash": True}
        if not ok or "BUILD DONE" not in log:
            raise SystemExit(f"cache.py: the build at {mhz:g} MHz failed, see {out}/console.log")
        s = dict(line.split(" ", 1) for line in (out / "summary.txt").read_text().splitlines())
        s["mhz"], s["table"] = mhz, (out / "utilization_hier.rpt").read_text()
        print(f"{mhz:g} MHz: setup {s['setup_slack_ns']} ns, hold {s['hold_slack_ns']} ns", flush=True)
        return s
    with cf.ThreadPoolExecutor(fpga.VIVADO_JOBS) as pool:
        runs = list(pool.map(one, args.mhz))
    good = [s for s in runs if "crash" not in s]
    if not good:
        raise SystemExit("cache.py: no build ended")
    lines = [f"{good[0]['part']}, Vivado {good[0]['vivado']}. Timing analysis, not a measurement on a board; paths to and from the pins are not timed.", "",
             "   MHz timing    setup    hold    path   logic levels  slowest path (setup, hold, path and its logic part in ns)"]
    for s in runs:
        if "crash" in s:
            lines.append(f"{s['mhz']:6g} no result: Vivado crashed")
            continue
        met = float(s["setup_slack_ns"]) >= 0 and float(s["hold_slack_ns"]) >= 0
        lines.append(f"{s['mhz']:6g} {'met' if met else 'MISSED':7} {s['setup_slack_ns']:>7} {s['hold_slack_ns']:>7} {s['path_ns']:>7} {s['logic_ns']:>7} "
                     f"{s['levels']:>6}  {s['from']} to {s['to']}")
        s["met"] = met
    best = [s for s in good if s["met"]]
    if best:
        lines += ["", f"Size at {best[-1]['mhz']:g} MHz (LUTs, of them as memory, flops, 36 Kbit and 18 Kbit block RAMs):"]
        for row in best[-1]["table"].splitlines():
            c = [x.strip() for x in row.split("|")]
            if len(c) > 9 and c[3].isdigit() and len(row[1:]) - len(row[1:].lstrip()) <= 5 and not c[1].startswith("("):
                lines.append(f"  {row[2:].split('|')[0].rstrip():32} {c[3]:>6} {c[5]:>6} {c[7]:>6} {c[8]:>4} {c[9]:>4}")
    return save(args, "fpga.txt", head, lines, 0)


def quick(args):
    args.shapes, args.seeds = ["small", "default"], "1:5"
    status = lint(args) | unit(args, 8000, together=True)
    args.seeds = "1:9"
    status |= random_programs(args)
    args.shapes = ["default"]
    sources = (pathlib.Path(os.environ["RVP_SRC"]) / "riscv-tests/isa").is_dir()
    if not sources:
        print("quick: no sources of riscv-tests here (a hosted runner), so only the directed tests")
        return status | programs(args, "directed/") | params(args)
    return status | programs(args, r"fence_i|directed/|compiled/(dhrystone|qsort)") | params(args) | pace(args)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["lint", "unit", "programs", "random", "pace", "params", "quick", "speed", "sweep", "fpga", "predictor"])
    ap.add_argument("--seeds", help="A:B, up to but not including B")
    ap.add_argument("--shapes", nargs="+", choices=list(SHAPES))
    ap.add_argument("--btb", type=int, default=0, metavar="N", help="programs, random, predictor: entries of the branch target buffer of the core")
    ap.add_argument("--save", action="store_true")
    ap.add_argument("--mhz", nargs="+", type=float, default=[90, 95, 100, 102.5, 105])
    args = ap.parse_args()
    if args.btb:
        if args.what not in ("programs", "random", "predictor"):
            raise SystemExit("cache.py: --btb is for programs, random and predictor")
        global BTB, WORK
        BTB, WORK = args.btb, WORK / f"btb{args.btb}"
    if args.save and "RVP_CACHE_DIR" in os.environ:
        raise SystemExit("cache.py: --save is for the RTL of the repository")
    return {"lint": lint, "unit": unit, "programs": programs, "random": random_programs, "pace": pace, "params": params, "quick": quick,
            "speed": speed, "sweep": sweep, "predictor": predictor, "fpga": fpga_builds}[args.what](args)


if __name__ == "__main__":
    sys.exit(main())
