#!/usr/bin/env python3
"""The caches and the AXI4 port around the FULL macro (docs/cache.md).

  cache.py lint                 every shape without a warning, and the parameter checks
  cache.py unit [--seeds A:B]   random traffic on the caches alone, in several shapes and bus timings
  cache.py programs             riscv-tests, the directed tests and compiled programs on rvp_cached_top,
                                in lockstep with Spike
  cache.py random [--seeds A:B] constrained-random programs in lockstep, every shape and bus timing
  cache.py quick                a short form of all of them; part of CI

Run through scripts/cache.sh. Everything is written below $RVP_WORK/cache.
"""
import argparse
import concurrent.futures as cf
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
# Timings of the bus memory (cache/tb/axi_mem.sv)
BUS = {"random": ["+mode=1"], "fast": ["+mode=0", "+lat=1"], "slow": ["+mode=0", "+lat=20"]}


def build(top, key, params, files, extra=(), lockstep=False):
    """Returns the simulator of a testbench of cache/tb, building it if a source is newer."""
    out = WORK / "build" / f"{top}_{key}"
    exe = out / "sim"
    deps = files + [REPO / "cache/tb/cache_monitor.svh", REPO / "tb/lockstep.cc", pathlib.Path(__file__)]
    if exe.exists() and exe.stat().st_mtime > sim.newest(deps):
        return exe
    shutil.rmtree(out, ignore_errors=True)
    (out / "src").mkdir(parents=True)
    for f in deps[:-1]:
        shutil.copy(f, out / "src" / f.name)
    cmd = ["verilator", "--binary", "--timing", "--assert", "-DRVP_ASSERT", "-Wno-fatal", "-Werror-USERERROR", "-O3", "--x-assign", "unique",
           "--x-initial", "unique", "-Isrc", "--top-module", top, "-Mdir", "obj", "-o", exe, "-j", "2", *extra]
    cmd += [f"-G{k}={v}" for k, v in params.items()] + [f"src/{f.name}" for f in files]
    if lockstep:
        flags = subprocess.run(["pkg-config", "--cflags", "--libs", "riscv-riscv", "riscv-disasm", "riscv-fesvr"],
                               env={**os.environ, "PKG_CONFIG_PATH": f"{sim.SPIKE}/lib/pkgconfig"}, capture_output=True, text=True, check=True).stdout.split()
        cflags = [f for f in flags if f.startswith(("-I", "-D", "-std"))] + [f"-I{sim.SPIKE}/include/softfloat", "-std=c++20"]
        cmd += ["-CFLAGS", " ".join(cflags), "-LDFLAGS", " ".join(f for f in flags if f not in cflags), out / "src/lockstep.cc"]
    if not sim.sh(cmd, out / "build.log", cwd=out) or not exe.exists():
        raise SystemExit(f"cache.py: building {top} {key} failed, see {out}/build.log")
    return exe


def build_unit(name):
    files = [RTL_DIR / f for f in RTL] + [REPO / "tb/bus_checker.sv"] + [REPO / "cache/tb" / f for f in ("axi_checker.sv", "axi_mem.sv", "cache_tb.sv")]
    return build("cache_tb", name, SHAPES[name], files)


def build_system(name, params=None):
    files = ([sim.RTL_DIR / f for f in sim.RTL] + [RTL_DIR / f for f in RTL + ["rvp_cached_top.sv"]] +
             [REPO / "tb/bus_checker.sv"] + [REPO / "cache/tb" / f for f in ("axi_checker.sv", "axi_mem.sv", "tb_cached.sv")] +
             [REPO / "tb" / f for f in sim.TB_VERILATOR])
    return build("tb_cached", name, params or SHAPES[name], files, ["-DRVP_RVFI"], lockstep=True)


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


def unit(args, ops=20000):
    seeds = sim.seed_range(args.seeds or "1:9")
    names = args.shapes or list(SHAPES)
    exes = build_all(build_unit, names)
    jobs = []
    for n in names:
        for bus, plus in {**BUS, "wberr": ["+mode=1", "+wberr"]}.items():
            for s in seeds if bus == "random" else seeds[:max(1, len(seeds) // 4)]:
                jobs.append((f"{n}/{bus}/{s}", lambda n=n, b=bus, s=s, p=plus: unit_run(exes[n], WORK / "unit" / f"{n}.{b}.{s}.log", s, p, ops)))
    results = sim.run_all(jobs)
    met = {}
    for r in results:
        for i, count, what in re.findall(r"^SITUATION (\d+) (\d+) (.*)", r.text, re.M):
            met[int(i), what] = met.get((int(i), what), 0) + int(count)
    never = [what for (i, what), n in sorted(met.items()) if n == 0]
    for what in never:
        print(f"SITUATION never met: {what}")
    failed = sum(not r.ok for r in results)
    line = (f"caches alone: {len(results)} runs in {len(names)} shapes, {failed} failed, {sum(r.accesses for r in results)} accesses, "
            f"{len(met) - len(never)} of {len(met)} situations met")
    print(line)
    args.lines = [line] + [f"  {n:9d}  {what}" for (i, what), n in sorted(met.items())]
    return 1 if failed or never or not met else 0


# --- Programs on the core with its caches -----------------------------------------------------------
def run(exe, hexfile, log, plus, seed=1, expected=None):
    return sim.run("verilator", exe, hexfile, log, plus, seed, expected)


def programs(args, only=None):
    """riscv-tests, the directed tests that run on rvp_full_top, and compiled programs."""
    names = args.shapes or ["default", "small"]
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

    todo = [(rvtest, (suite, src)) for suite, src in sim.rvtests_sources() if wanted(f"{suite}/{src.stem}")]
    todo += [(directed, (src,)) for src in sorted((REPO / "sw/directed").glob("*.S"))
             if wanted(f"directed/{src.stem}") and sim.applies(src, "full") and sim.device_for(src, "full") == "full"]
    todo += [(compiled, (name,)) for name in ["coremark", "dhrystone"] + bench.SMALL if wanted(f"compiled/{name}")]
    with cf.ThreadPoolExecutor(JOBS) as pool:
        tests = list(pool.map(lambda t: t[0](*t[1]), todo))
    print(f"programs: {len(tests)} built", flush=True)
    for shape_name in names:
        for name, hexfile, extra, check in tests:
            for timing, plus, seed in timings:
                def one(exe=exes[shape_name], h=hexfile, plus=plus + extra, seed=seed, check=check, name=name,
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
    print(f"random: seeds {seeds.start} to {seeds.stop - 1}, {len(BUS)} bus timings on {', '.join(names)}")
    results = sim.run_all([(f"seed{s}", lambda s=s: one(s)) for s in seeds])
    args.lines = [f"random programs: {len(results)} programs, {len(names) * len(BUS)} runs each, {sum(not r.ok for r in results)} failed, "
                  f"{sum(r.number('records') for r in results)} instructions compared with Spike, {sum(r.number('traps') for r in results)} exceptions, "
                  f"{sum(r.number('interrupts') for r in results)} interrupts"]
    return sim.summary("cached_random", results)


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

    def one(name):
        cmd, reject = jobs[name]
        ok = sim.sh(cmd, out / f"{name}.log", cwd=out)
        text = (out / f"{name}.log").read_text()
        return (not ok and reject in text) if reject else (ok and "%Warning" not in text)
    with cf.ThreadPoolExecutor(JOBS) as pool:
        results = dict(zip(jobs, pool.map(one, jobs)))
    ice = out / "iverilog.log"
    results["iverilog"] = sim.sh(["iverilog", "-g2012", "-Wall", "-DRVP_RVFI", "-DRVP_ASSERT", "-s", "rvp_cached_top", "-o", "/dev/null", *files], ice) and not [
        line for line in ice.read_text().splitlines()[1:] if "constant selects in always_* processes" not in line]
    bad = [n for n, ok in results.items() if not ok]
    print(f"lint of the caches: {len(results)} runs, " + (f"FAILED: {' '.join(bad)} (logs in {out})" if bad else "all clean"))
    return 1 if bad else 0


def quick(args):
    args.shapes, args.seeds = ["small", "default"], "1:5"
    status = lint(args) | unit(args, 8000)
    args.seeds = "1:9"
    status |= random_programs(args)
    args.shapes = ["default"]
    sources = (pathlib.Path(os.environ["RVP_SRC"]) / "riscv-tests/isa").is_dir()
    if not sources:
        print("quick: no sources of riscv-tests here (a hosted runner), so only the directed tests")
    return status | programs(args, r"fence_i|directed/|compiled/(dhrystone|qsort)" if sources else "directed/")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["lint", "unit", "programs", "random", "quick"])
    ap.add_argument("--seeds", help="A:B, up to but not including B")
    ap.add_argument("--shapes", nargs="+", choices=list(SHAPES))
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    return {"lint": lint, "unit": unit, "programs": programs, "random": random_programs, "quick": quick}[args.what](args)


if __name__ == "__main__":
    sys.exit(main())
