#!/usr/bin/env python3
"""Compiled programs on the RTL (docs/spec.md sections 8.2 and 11).

  bench.py score [--btb] [--save]
                            CoreMark and Dhrystone on FULL with zero-wait memories, in lockstep with
                            Spike; --save writes results/bench/scores.txt, or results/predictor/scores.txt with --btb,
                            which gives the core a branch target buffer of 16 entries (docs/predictor.md)
  bench.py mulstep [--save] CoreMark on FULL for every width of the multiplier; results/bench/mul_step.txt
  bench.py lockstep         CoreMark, Dhrystone and small programs from riscv-tests on FULL and on
                            both TINY configurations, zero-wait and random memory timing, in lockstep

The benchmark sources are used unmodified from the setup script's pinned copies; CoreMark's are
checked against its own list of checksums before every build. Every score is simulated, core only,
with one-cycle memories. Run through scripts/bench.sh.
"""
import argparse
import os
import pathlib
import re
import subprocess
import sys

import provenance
import sim

REPO, WORK, SRC = sim.REPO, sim.WORK.parent / "bench", pathlib.Path(os.environ["RVP_SRC"])
PORT = REPO / "sw/bench"
SMALL = ["median", "multiply", "qsort", "rsort", "towers", "vvadd", "memcpy"]
TUNED = "-O3 -funroll-loops -fno-tree-loop-distribute-patterns -mtune=sifive-3-series"
FLAG_SETS = {"O2": "-O2", "tuned": TUNED}
LOCKSTEP_CONFIGS = ["full", "btb", "tiny1", "tiny2"]
# CoreMark says this of the one-iteration lockstep runs, which are no score. A score needs its
# "Correct operation validated" line, which it prints only after ten seconds by its own clock.
SHORT = "ERROR! Must execute for at least 10 secs for a valid result!"


def compile_program(name, config, flags, iterations=0, relax=False):
    """Returns the hex file of one program for one configuration. relax: the linker may shorten calls to JAL."""
    c = sim.params_of(config)
    out = WORK / config / f"{name}{flags.replace(' ', '')[:12]}{'_relax' if relax else ''}"
    out.mkdir(parents=True, exist_ok=True)
    elf = out / f"{name}.elf"
    base = [sim.PREFIX + "gcc", f"-march={sim.march(config)}", "-mabi=" + ("ilp32e" if c["RV32E"] else "ilp32"),
            "-mcmodel=medany", *([] if relax else ["-mno-relax"]), *flags.split(), "-fno-common", "-ffunction-sections", "-fdata-sections"]
    port = [PORT / "crt0.S", PORT / "syscalls.c"]
    # Each file is compiled on its own, and there is no link-time optimisation.
    if name == "coremark":
        d = SRC / "coremark"
        if subprocess.run(["md5sum", "-c", "--quiet", "coremark.md5"], cwd=d, capture_output=True).returncode:
            raise SystemExit("bench.py: a CoreMark benchmark file is not the original one")
        files = [d / f for f in ("core_list_join.c", "core_main.c", "core_matrix.c", "core_state.c", "core_util.c")]
        files += [PORT / "coremark/core_portme.c"]
        opts = ["-I", d, "-I", PORT / "coremark", f"-DITERATIONS={iterations}", "-DPERFORMANCE_RUN=1", f'-DFLAGS_STR="{flags}"']
    elif name == "dhrystone":
        d = SRC / "dhrystone"
        files = [d / "dhry_1.c", d / "dhry_2.c", PORT / "dhrystone/times.c"]
        # C89 because the sources are older than ANSI C; inlining across procedures is ruled out by
        # the benchmark's own rules.
        opts = ["-I", PORT / "dhrystone", "-I", d, "-DHZ=1000000", f'-DSTDIN_TEXT="{iterations}\\n"', "-fno-inline",
                "-DMAIN_RETURNS_NOTHING"]
    else:
        d = SRC / "riscv-tests/benchmarks"
        files = sorted((d / name).glob("*.c")) + [PORT / "small/port.c"]
        opts = ["-I", d / "common", "-I", d / name, "-I", SRC / "riscv-tests/env"]
    objects = []
    for f in port + files:
        o = out / (f.stem + ".o")
        std = ["-std=gnu89", "-w"] if f.parent.name == "dhrystone" and f.name.startswith("dhry_") else ["-std=gnu17", "-Wno-implicit-int"]
        if not sim.sh([*base, *std, *opts, "-c", f, "-o", o], out / f"{f.stem}.log"):
            raise SystemExit(f"bench.py: compiling {f.name} for {config} failed, see {out}/{f.stem}.log")
        objects.append(o)
    origin = 0x80000000 if c["RESET_PC"] else 0x100
    if not sim.sh([*base, "-nostartfiles", "-static", "-Wl,--gc-sections", "-Wl,--no-warn-rwx-segments", "-T", PORT / "bench.ld",
                   f"-Wl,--defsym=TEXT_ORIGIN={origin}", *objects, "-o", elf], out / "link.log"):
        raise SystemExit(f"bench.py: linking {name} for {config} failed, see {out}/link.log")
    return sim.elf_to_hex(elf)


def console(text):
    """What the program printed: every line of the log that is not the testbench's."""
    return "\n".join(line for line in text.splitlines() if not re.match(r"^(TB |\$ |- |COV|ROW)", line))


def coremark_ok(text):
    """The checksums of the benchmark's own performance run, seeds 0 0 0x66, 2000 bytes."""
    want = {"seedcrc": "0xe9f5", "[0]crclist": "0xe714", "[0]crcmatrix": "0x1fd7", "[0]crcstate": "0x8e3a"}
    return all(re.search(re.escape(k) + r"\s*: " + v, text) for k, v in want.items())


def dhrystone_ok(text, runs):
    """Every final value of the benchmark next to its own "should be" line."""
    pairs = re.findall(r": +(.*)\n +should be: +(.*)", text)
    bad = [(a, b) for a, b in pairs if "implementation-dependent" not in b and
           a.strip() != (str(runs + 10) if "Number_Of_Runs" in b else b.strip())]
    return len(pairs) >= 18 and not bad


def simulate(exe, hexfile, log, plus, seed=1, expected=None):
    return sim.run("verilator", exe, hexfile, log, plus + ["+zeroram", "+timeout=200000000"], seed, expected)


def score(args):
    head = provenance.rtl_tree()
    config = "btb" if args.btb else "full"
    exe = sim.build_sims([("verilator", config)])[("verilator", config)]
    gcc = subprocess.run([sim.PREFIX + "gcc", "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    lines, bad, jobs, runs = [], 0, [], {}
    iterations, dhry_runs = 40, 20000
    for key, flags in FLAG_SETS.items():
        for name, n in (("coremark", iterations), ("dhrystone", dhry_runs)):
            hexfile = compile_program(name, "full", flags, n)
            jobs.append((f"{name}/{key}", lambda a=(hexfile, name, key): simulate(exe, a[0], WORK / f"score_{config}_{a[1]}_{a[2]}.log", ["+mode=0"])))
    for r in sim.run_all(jobs):
        runs[r.name] = r
    for key, flags in FLAG_SETS.items():
        r = runs[f"coremark/{key}"]
        ticks = re.search(r"Total ticks\s*: (\d+)", r.text)
        ok = r.ok and coremark_ok(r.text) and "Correct operation validated" in r.text and ticks is not None
        bad += not ok
        per = int(ticks.group(1)) / iterations if ticks else float("nan")
        lines += [f"CoreMark 1.0, {iterations} iterations, 2000 bytes, {flags}",
                  f"  {ticks.group(1) if ticks else '?'} cycles, {per:.0f} per iteration: {1e6 / per:.2f} CoreMark/MHz",
                  f"  {'checksums right, validated by the benchmark itself, same as Spike in lockstep' if ok else 'NOT VALID'}"]
    for key, flags in FLAG_SETS.items():
        r = runs[f"dhrystone/{key}"]
        t = re.search(r"Microseconds for one run through Dhrystone:\s*([\d.]+)", r.text)
        ok = r.ok and dhrystone_ok(r.text, dhry_runs) and t is not None
        bad += not ok
        per = float(t.group(1)) if t else float("nan")
        lines += [f"Dhrystone 2.1, {dhry_runs} runs, {flags} -fno-inline, string functions of newlib 4.5.0",
                  f"  {per:.1f} cycles per run: {1e6 / (1757 * per):.2f} DMIPS/MHz",
                  f"  {'final values right, same as Spike in lockstep' if ok else 'NOT VALID'}"]
    text = "\n".join(lines) + "\n"
    print(text, end="")
    if args.save:
        f = REPO / "results" / ("predictor" if args.btb else "bench") / "scores.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(f"# Written by scripts/bench.py. FULL (rvp_full_top){' with a branch target buffer of 16 entries' if args.btb else ''} in Verilator with one-cycle memories.\n"
                     "# Simulated, core only, not measured on silicon; the CoreMark figure is not certified by EEMBC.\n"
                     f"# Compiler: {gcc}\n# git tree of rtl/: {head}\n" + text)
    return 1 if bad else 0


def mulstep(args):
    """CoreMark for each width of the multiplier, for the comparison in docs/physical.md."""
    head, steps, iterations = provenance.rtl_tree(), (2, 4, 8, 16, 32), 30
    for s in steps:
        sim.CONFIGS[f"full_s{s}"] = dict(sim.CONFIGS["full"], MUL_STEP=s)
    sims = sim.build_sims([("verilator", f"full_s{s}") for s in steps])
    jobs, lines, bad = [], [], 0
    for key, flags in FLAG_SETS.items():
        hexfile = compile_program("coremark", "full", flags, iterations)
        for s in steps:
            jobs.append((f"{s}/{key}", lambda e=sims[("verilator", f"full_s{s}")], h=hexfile, s=s, k=key:
                         simulate(e, h, WORK / f"mulstep_{s}_{k}.log", ["+mode=0"])))
    runs = {r.name: r for r in sim.run_all(jobs)}
    for key, flags in FLAG_SETS.items():
        lines.append(f"CoreMark 1.0, {iterations} iterations, 2000 bytes, {flags}")
        for s in steps:
            r = runs[f"{s}/{key}"]
            ticks = re.search(r"Total ticks\s*: (\d+)", r.text)
            ok = r.ok and coremark_ok(r.text) and ticks is not None
            bad += not ok
            per = int(ticks.group(1)) / iterations if ticks else float("nan")
            lines.append(f"  MUL_STEP {s:2d}: {per:.0f} cycles per iteration, {1e6 / per:.3f} CoreMark/MHz{'' if ok else '  NOT VALID'}")
    text = "\n".join(lines) + "\n"
    print(text, end="")
    if args.save:
        f = REPO / "results/bench/mul_step.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("# Written by scripts/bench.py. FULL (rvp_full_top) with other widths of the multiplier, in Verilator, one-cycle\n"
                     f"# memories, in lockstep with Spike. The reported score is the one in scores.txt, from a longer run.\n# git tree of rtl/: {head}\n" + text)
    return 1 if bad else 0


def lockstep(args):
    sims = sim.build_sims([("verilator", c) for c in LOCKSTEP_CONFIGS])
    jobs = []
    for c in LOCKSTEP_CONFIGS:
        for name in ["coremark", "dhrystone"] + SMALL:
            n = {"coremark": 1, "dhrystone": 200}.get(name, 0)
            hexfile = compile_program(name, c, "-O2", n)

            def one(mode, plus, a=(name, c, hexfile, n)):
                r = simulate(sims[("verilator", a[1])], a[2], WORK / a[1] / f"{a[0]}.{mode}.log", plus, 11,
                             SHORT if a[0] == "coremark" else None)
                valid = {"coremark": coremark_ok, "dhrystone": lambda t: dhrystone_ok(t, a[3])}.get(a[0], lambda t: True)
                if r.ok and not valid(r.text):
                    r.ok, r.note = False, "wrong result"
                return r
            for mode, plus in (("zero", ["+mode=0"]), ("random", ["+mode=1"])):
                jobs.append((f"{c}/{name}/{mode}", lambda m=mode, p=plus, f=one: f(m, p)))
    return sim.summary("compiled", sim.run_all(jobs))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["score", "lockstep", "mulstep"])
    ap.add_argument("--btb", action="store_true")
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    if args.btb and args.what != "score":
        ap.error("--btb is for score only")
    return {"score": score, "lockstep": lockstep, "mulstep": mulstep}[args.what](args)


if __name__ == "__main__":
    sys.exit(main())
