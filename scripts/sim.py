#!/usr/bin/env python3
"""Builds the simulators and runs test programs on them (docs/spec.md sections 8.1 and 8.2).

  sim.py directed [NAME...]     the directed tests of sw/directed, every configuration and mode
  sim.py rvtests                riscv-tests (rv32ui, rv32um, rv32mi) on the FULL configuration
  sim.py random [--seeds A:B]   constrained-random programs in lockstep, several memory timings each
  sim.py xsim [--seeds A:B]     the same programs on both simulators; the retirement logs must agree
  sim.py inject                 the lockstep checker finds a corrupted result at the right record
  sim.py pins                   the pins behave the same with and without the trace port
  sim.py system                 the TINY system: self-test firmware and compiled programs on every board
  sim.py midreset               a reset in the middle of a run leaves nothing behind
  sim.py build CONFIG...        only build the simulators of some configurations

Run it through scripts/sim.sh, which sets up the tool paths. Everything is written below
$RVP_WORK/sim. The exit status is non-zero if any run fails. Standard library only.
"""
import argparse
import concurrent.futures as cf
import itertools
import os
import pathlib
import random
import re
import shlex
import shutil
import subprocess
import sys
import time

REPO = pathlib.Path(os.environ["RVP_REPO"])
RTL_DIR = pathlib.Path(os.environ.get("RVP_RTL_DIR") or REPO / "rtl")       # a faulty copy, see faults.py
if "RVP_RTL_DIR" in os.environ and "--save" in sys.argv:       # in every script that uses this one: results name the RTL of the repository
    raise SystemExit(f"{pathlib.Path(sys.argv[0]).name}: --save is for the RTL of the repository, and RVP_RTL_DIR is set")
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "sim"
SPIKE = os.environ["RVP_SPIKE_PREFIX"]
PREFIX = os.environ["RISCV_PREFIX"]
JOBS = int(os.environ.get("JOBS", str(max(2, min(6, (os.cpu_count() or 4) - 2)))))
# For scripts/faults.py: a faulty core often hangs, so its runs end after this many cycles instead of
# two million, and the directed tests run under Verilator only.
FAULT_CYCLES = os.environ.get("RVP_FAULT_CYCLES")
RUN_TIMEOUT = 600                       # seconds of wall-clock time for one simulation
# Set by scripts/coverage.py: Verilator builds with coverage counters and tb/func_cover, and
# every run leaves its counts in this directory. Such a build has no assertions, so that they
# do not count as code; the same tests run with them in the normal builds.
COVERAGE = os.environ.get("RVP_COVERAGE_DIR")

# --- Configurations -------------------------------------------------------------------------------
# The two products, TINY with both depths under consideration, and the parameter sweep of
# section 8.2.
CONFIGS = {
    "full":       dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=3, RF_RESET=0, RESET_PC=0x80000000),
    "tiny1":      dict(RV32E=1, EXT_M=0, MUL_STEP=8,  FETCH_DEPTH=1, RF_RESET=1, RESET_PC=0),
    "tiny2":      dict(RV32E=1, EXT_M=0, MUL_STEP=8,  FETCH_DEPTH=2, RF_RESET=1, RESET_PC=0),
    "full_i":     dict(RV32E=0, EXT_M=0, MUL_STEP=8,  FETCH_DEPTH=3, RF_RESET=0, RESET_PC=0x80000000),
    "full_d1":    dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=1, RF_RESET=0, RESET_PC=0x80000000),
    "full_d2":    dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=2, RF_RESET=0, RESET_PC=0x80000000),
    "full_rst":   dict(RV32E=0, EXT_M=1, MUL_STEP=32, FETCH_DEPTH=3, RF_RESET=1, RESET_PC=0x80000000),
    "tiny1_nrst": dict(RV32E=1, EXT_M=0, MUL_STEP=8,  FETCH_DEPTH=1, RF_RESET=0, RESET_PC=0),
    "tiny2_m":    dict(RV32E=1, EXT_M=1, MUL_STEP=1,  FETCH_DEPTH=2, RF_RESET=1, RESET_PC=0),
    # The core with a branch target buffer (docs/predictor.md), and with the smallest one, in which
    # entries are replaced all the time.
    "btb":        dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=3, RF_RESET=0, RESET_PC=0x80000000, BTB_ENTRIES=16),
    "btb4":       dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=3, RF_RESET=0, RESET_PC=0x80000000, BTB_ENTRIES=4),
    # The same core with tb/btb_random.sv in place of the buffer: it predicts anything at any time. Without cost checks.
    "btbx":       dict(RV32E=0, EXT_M=1, MUL_STEP=8,  FETCH_DEPTH=3, RF_RESET=0, RESET_PC=0x80000000, BTB_ENTRIES=16),
}
STAND_IN = {"btbx": {"rvp_btb.sv": "btb_random.sv"}}      # configuration: files of rtl/ that a file of tb/ replaces
MAIN = ["full", "tiny1", "tiny2"]
# The TINY system with its serial memories, both fetch depths (tb/tb_tiny_sys.sv). "real" has the
# start-up wait of the product, not a short one, and the flash part whose quad-enable bit is fixed.
SYSTEMS = {"sys1": "tiny1", "sys2": "tiny2", "sys1_real": "tiny1", "sys2_real": "tiny2"}

# The device under test is rvp_full_top with the parameters of the configuration. The name of a
# configuration with "@core" behind it means rvp_core alone, whose three interrupt inputs the
# testbench drives itself (section 8.2).
def params_of(config):
    if config in SYSTEMS:
        return {**CONFIGS[SYSTEMS[config]], "TOP": 2}
    name, _, device = config.partition("@")
    return {**CONFIGS[name], "TOP": 0 if device == "core" else 1}

RTL = ["rvp_pkg.sv", "rvp_alu.sv", "rvp_decode.sv", "rvp_regfile.sv", "rvp_btb.sv", "rvp_fetch.sv",
       "rvp_muldiv.sv", "rvp_csr.sv", "rvp_rvfi.sv", "rvp_core.sv", "rvp_timer.sv",
       "rvp_rst_sync.sv", "rvp_sync2.sv", "rvp_full_top.sv"]
TB = ["bus_checker.sv", "mem_port.sv", "tb_top.sv"]
RTL_SYSTEM = [f for f in RTL if f != "rvp_full_top.sv"] + ["rvp_qspi_bridge.sv", "rvp_tiny_sys.sv"]
TB_SYSTEM = ["bus_checker.sv", "bridge_pin_props.sv", "models/spi_flash_model.sv", "models/spi_psram_model.sv",
             "tb_tiny_sys.sv"]
TB_VERILATOR = ["hazard_cover.sv", "irq_latency.sv", "hazard_bind.sv"]
TB_COVERAGE = ["func_cover.sv", "predict_cover.sv", "func_cover.cc", "coverage.vlt"]

# --- Hazard rows that cannot occur ----------------------------------------------------------------
# The applicability table of section 8.2: rows that need wait states, and rows that need two or
# three instructions in adjacent stages.
ROWS_NEED_WAITS = {9, 10, 22, 23, 24, 26, 28}
ROWS_NEED_NEIGHBOURS = {1: {1, 2, 3, 5, 6, 11, 12, 21, 25, 27}, 2: {3}, 3: set()}


def rows_na(config):
    """Two sets for the zero-wait mode: rows that cannot occur, and rows that no test has to
    show. The second set is for the combination of a short FIFO with the M extension, which is
    not a product: the instruction behind a multiply is next to it, all others are not."""
    c = params_of(config)
    apart = ROWS_NEED_NEIGHBOURS[c["FETCH_DEPTH"]]
    if c["EXT_M"]:
        return ROWS_NEED_WAITS, apart
    return ROWS_NEED_WAITS | apart | {6}, set()     # EX waits for nothing but the memory: no H6


def march(config):
    c = params_of(config)
    return "rv32" + ("e" if c["RV32E"] else "i") + ("m" if c["EXT_M"] else "") + "_zicsr_zifencei"


def sh(cmd, log, timeout=1800, cwd=None):
    """Runs a command with its output in a log file; returns True on exit status 0."""
    with open(log, "w") as f:
        f.write("$ " + " ".join(shlex.quote(str(c)) for c in cmd) + "\n")
        f.flush()
        try:
            return subprocess.run([str(c) for c in cmd], stdout=f, stderr=subprocess.STDOUT,
                                  stdin=subprocess.DEVNULL, timeout=timeout, cwd=cwd).returncode == 0
        except subprocess.TimeoutExpired:
            f.write("\nTIMEOUT\n")
            return False


# --- Simulators -----------------------------------------------------------------------------------
def newest(paths):
    return max(p.stat().st_mtime for p in paths)


def build_sim(sim, config, rvfi=True):
    """Returns the path of the simulator, building it if a source is another one than at the last build. Without the trace
    port there is no lockstep checker and no hazard cover module."""
    out = WORK / "build" / (f"{sim}_{config}" + ("" if rvfi else "_norvfi"))
    exe = out / ("sim" if sim == "verilator" else "sim.vvp")
    system = config in SYSTEMS
    other = STAND_IN.get(config.partition("@")[0], {})
    files = [REPO / "tb" / other[f] if f in other else RTL_DIR / f for f in (RTL_SYSTEM if system else RTL)]
    files += [REPO / "tb" / f for f in (TB_SYSTEM if system else TB)]
    deps = files + [REPO / "tb" / f for f in ([] if system else TB_VERILATOR) + (TB_COVERAGE if COVERAGE else [])]
    deps += [REPO / "tb/lockstep.cc", pathlib.Path(__file__)]
    # Compared by content, because RVP_RTL_DIR can name a copy that is older than the last build.
    same = lambda f: (out / "src" / f.name).exists() and (out / "src" / f.name).read_bytes() == f.read_bytes()
    if exe.exists() and exe.stat().st_mtime > deps[-1].stat().st_mtime and all(same(f) for f in deps[:-1]):
        return exe
    # The sources are copied next to the build: make cannot handle a space in a path.
    shutil.rmtree(out, ignore_errors=True)
    (out / "src").mkdir(parents=True)
    for f in deps[:-1]:
        shutil.copy(f, out / "src" / f.name)
    files = [f"src/{f.name}" for f in files]
    params = {k: (f"32'h{v:08x}" if k == "RESET_PC" else str(v)) for k, v in params_of(config).items()}
    if system:
        params = {k: params[k] for k in ("FETCH_DEPTH", "RF_RESET")} | (
            {"STARTUP_CYCLES": "0", "FLASH_IQ": "1'b1"} if config.endswith("_real") else {})
    defines = ([] if COVERAGE else ["-DRVP_ASSERT"]) + (["-DRVP_RVFI"] if rvfi else [])
    if sim == "verilator":
        flags = subprocess.run(["pkg-config", "--cflags", "--libs", "riscv-riscv", "riscv-disasm", "riscv-fesvr"],
                               env={**os.environ, "PKG_CONFIG_PATH": f"{SPIKE}/lib/pkgconfig"},
                               capture_output=True, text=True, check=True).stdout.split()
        cflags = [f for f in flags if f.startswith(("-I", "-D", "-std"))] + [f"-I{SPIKE}/include/softfloat", "-std=c++20"]
        ldflags = [f for f in flags if f not in cflags]
        cmd = ["verilator", "--binary", "--timing", "--assert", *defines,
               "-Wno-fatal", "-Werror-USERERROR", "-O3", "--x-assign", "unique", "--x-initial", "unique",
               "--top-module", "tb_tiny_sys" if system else "tb_top", "-Mdir", "obj", "-o", exe, "-j", "2",
               "-CFLAGS", " ".join(cflags), "-LDFLAGS", " ".join(ldflags)]
        cmd += [f"-G{k}={v}" for k, v in params.items()]
        if COVERAGE:
            cmd += ["--coverage", "src/coverage.vlt"]
        cmd += files
        if COVERAGE and rvfi:
            cmd += ["src/func_cover.sv", "src/predict_cover.sv", out / "src/func_cover.cc"]
        if rvfi:
            cmd += ([] if system else [f"src/{f}" for f in TB_VERILATOR]) + [out / "src/lockstep.cc"]
    else:
        cmd = ["iverilog", "-g2012", *defines, "-s", "tb_top", "-o", exe]
        cmd += [f"-Ptb_top.{k}={v}" for k, v in params.items()] + files
    if not sh(cmd, out / "build.log", cwd=out) or not exe.exists():
        raise SystemExit(f"sim.py: building {sim} {config} failed, see {out}/build.log")
    return exe


def build_sims(pairs):
    pairs = list(dict.fromkeys(pairs))
    with cf.ThreadPoolExecutor(max(1, JOBS // 2)) as pool:
        return dict(zip(pairs, pool.map(lambda p: build_sim(*p), pairs)))


# --- Programs -------------------------------------------------------------------------------------
def build_program(src, out, config, defines=()):
    """Assembles one test of sw/directed style for a configuration; returns the hex file."""
    c = params_of(config)
    out.mkdir(parents=True, exist_ok=True)
    elf = out / (src.stem + ".elf")
    origin = 0x80000000 if c["RESET_PC"] else 0x100
    cmd = [PREFIX + "gcc", f"-march={march(config)}", "-mabi=" + ("ilp32e" if c["RV32E"] else "ilp32"),
           "-mcmodel=medany", "-mno-relax", "-nostdlib", "-nostartfiles", "-static", "-Wl,--no-warn-rwx-segments",
           f"-DDEPTH={c['FETCH_DEPTH']}", f"-DMUL_STEP={c['MUL_STEP']}", *defines, "-I", REPO / "sw/common",
           "-T", REPO / "sw/common" / ("tiny_sys.ld" if c["TOP"] == 2 else "link.ld"),
           "-Wl,--defsym=" + ("COPY_DATA=0" if c["TOP"] == 2 else f"TEXT_ORIGIN={origin}"), src, "-o", elf]
    if c["EXT_M"]:
        cmd.insert(1, "-DEXT_M")
    if c["TOP"]:
        cmd.insert(1, "-DHAS_TIMER")
    if not sh(cmd, out / (src.stem + ".build.log")):
        raise SystemExit(f"sim.py: assembling {src.name} for {config} failed, see {out}/{src.stem}.build.log")
    return elf_to_hex(elf, flat=c["TOP"] == 2)


def directives(src):
    """The comment lines of a directed test that say how it is run:
         needs: M       only where the M extension exists       needs: E   only on RV32E
         needs: timer   only on rvp_full_top                    device: core   on rvp_core alone
         needs: btb     only with a branch target buffer
         lockstep: off  without the reference model; a row of the table in section 8.1 says why
         sweep: drsp A B  as well with every data response delay from A to B, the rest zero-wait"""
    return set(re.findall(r"^// (needs|device|lockstep): (\w+)$", src.read_text(), re.M))


def applies(src, config):
    d = directives(src)
    if ("needs", "M") in d and not params_of(config)["EXT_M"]:
        return False
    if ("needs", "btb") in d and not params_of(config).get("BTB_ENTRIES"):
        return False
    return not (("needs", "E") in d and not params_of(config)["RV32E"])


def device_for(src, config):
    """A test runs on rvp_full_top unless it says otherwise."""
    return config + "@core" if ("device", "core") in directives(src) else config


def elf_to_hex(elf, flat=False):
    hexfile = elf.with_suffix(".hex")
    r = subprocess.run([sys.executable, "-I", REPO / "scripts/elf2hex.py", elf, hexfile] + ["--flat"] * flat, capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"{elf}: {r.stderr.strip()}")
    return hexfile


# --- Runs -----------------------------------------------------------------------------------------
RUN_NUMBER = itertools.count()


class Result:
    def __init__(self, name, ok, note, log, text, seconds):
        self.name, self.ok, self.note, self.log, self.text, self.seconds = name, ok, note, log, text, seconds

    def number(self, key):
        m = re.search(rf"\b{key}=(\d+)", self.text)
        return int(m.group(1)) if m else 0


def run(sim, exe, hexfile, log, plusargs=(), seed=1, expected=None):
    """One simulation. Passed means: the verdict line says so and nothing else complained.
    `expected` is one exact line of the program's output that would otherwise count as a complaint."""
    args = hexfile.with_suffix(".args").read_text().split()
    cmd = ([exe, f"+verilator+rand+reset+2", f"+verilator+seed+{seed}"] if sim == "verilator" else ["vvp", exe])
    cmd += [f"+hex={hexfile}", *args, f"+seed={seed}", *plusargs]
    if FAULT_CYCLES:
        cmd += [f"+timeout={FAULT_CYCLES}"]
    if COVERAGE:
        counts = pathlib.Path(COVERAGE) / exe.parent.name / f"{next(RUN_NUMBER)}"
        counts.parent.mkdir(parents=True, exist_ok=True)
        cmd += [f"+verilator+coverage+file+{counts}.dat", f"+fcov={counts}.bins"] + ([] if "+rows" in plusargs else ["+rows"])
    log.parent.mkdir(parents=True, exist_ok=True)
    t = time.time()
    ended = sh(cmd, log, timeout=RUN_TIMEOUT)
    text = log.read_text(errors="replace")
    verdict = re.search(r"^TB (PASS|FAIL).*", text, re.M)
    if expected:
        text = "\n".join(line for line in text.splitlines() if line != expected)
    bad = re.search(r"Assertion failed|%Error|^ERROR|MISMATCH|TB ERROR|\bERROR:", text, re.M)
    ok = ended and bool(verdict) and verdict.group(1) == "PASS" and not bad
    note = verdict.group(0) if verdict else "no verdict line"
    if bad:
        note += "; " + text[bad.start():].splitlines()[0][:120]
    if COVERAGE:
        with open(f"{counts}.bins", "a") as f:
            for key, prefix in ((r"TB rows needed=\w+ hit=(\w+)", "row/H"), (r"TB latency checked=\d+ situations=(\w+)", "latency/")):
                m = re.search(key, text)
                f.writelines(f"{prefix}{i} 1\n" for i in range(32) if m and int(m.group(1), 16) >> i & 1)
    return Result("", ok, note, log, text, time.time() - t)


def run_all(jobs):
    """jobs: list of (name, callable returning Result). Prints failures as they come."""
    results = []
    with cf.ThreadPoolExecutor(JOBS) as pool:
        futures = {pool.submit(fn): name for name, fn in jobs}
        for f in cf.as_completed(futures):
            r = f.result()
            r.name = futures[f]
            if not r.ok:
                print(f"FAIL {r.name}: {r.note}\n     log: {r.log}", flush=True)
            results.append(r)
    return sorted(results, key=lambda r: r.name)


def summary(suite, results, extra_failures=0, what="instructions compared with Spike"):
    failed = [r for r in results if not r.ok]
    records = sum(r.number("records") for r in results)
    (WORK / suite).mkdir(parents=True, exist_ok=True)
    with open(WORK / suite / "summary.txt", "w") as f:
        for r in results:
            f.write(f"{'pass' if r.ok else 'FAIL'}  {r.name:44s} {r.note}\n")
    more = "".join(f", {n} {text}" for key, text in (("traps", "exceptions"), ("interrupts", "interrupts"))
                   if (n := sum(r.number(key) for r in results)))
    print(f"{suite}: {len(results)} runs, {len(failed)} failed, "
          f"{records} {what}{more}" + (f", {extra_failures} other failures" if extra_failures else ""))
    return 1 if failed or extra_failures else 0


# --- The directed tests -----------------------------------------------------------------------------
# Memory modes: name -> (plusargs, seeds). The fixed delays make the rows that need wait states
# occur by construction; "dslow" has a fast instruction side and a slow data side, which brings
# instructions into adjacent stages at every FETCH_DEPTH; in "dlate" a response takes longer than
# a divide.
MODES = {
    "zero":   (["+mode=0", "+cycles"], [1]),
    "random": (["+mode=1"], [1, 2, 3, 4]),
    "slow":   (["+mode=2"], [1]),
    "fix12":  (["+mode=3", "+rdy=1", "+rsp=2"], [1]),
    "fix03":  (["+mode=3", "+rdy=0", "+rsp=3"], [1]),
    "fix21":  (["+mode=3", "+rdy=2", "+rsp=1"], [1]),
    "dslow":  (["+imode=0", "+dmode=3", "+drdy=3", "+drsp=4"], [1]),
    "dlate":  (["+imode=0", "+dmode=3", "+drdy=3", "+drsp=40"], [1]),
}


# Situations of the latency table (section 3.4) that some directed test has to show in the
# zero-wait mode; the bits are those of tb/irq_latency.sv. Every interrupt taken in a zero-wait
# run is checked against the table, in every suite.
LATENCY_ROWS = {0: "an instruction leaves decode", 1: "load-use hold", 2: "CSR in WB", 3: "CSR in MEM",
                4: "CSR in EX", 5: "taken transfer", 6: "MRET or FENCE.I in WB", 7: "the same in MEM",
                8: "the same in EX", 9: "decode empty", 10: "multiply or divide"}


def latency_na(config):
    """With one fetch entry decode gets an instruction every third cycle at most (section 5.3), so
    it is empty while the instruction ahead is in EX or MEM: no load-use hold, and no CSR
    instruction there. Without the M extension there is no multiply."""
    c = params_of(config)
    return ({1, 3, 4} if c["FETCH_DEPTH"] == 1 else set()) | (set() if c["EXT_M"] else {10})


def lockstep_args(src):
    """Tests of what Spike does differently (table in section 8.1) run without it and say so."""
    return ["+nolockstep"] if ("lockstep", "off") in directives(src) else []


def directed(args):
    sources = sorted((REPO / "sw/directed").glob("*.S"))
    if args.names:
        sources = [s for s in sources if any(n in s.stem for n in args.names)]
    configs = args.configs or list(CONFIGS)
    cases = [(c, s, device_for(s, c)) for c in configs for s in sources if applies(s, c)]
    sims = build_sims([("verilator", d) for _, _, d in cases] +
                      [("iverilog", d) for c, _, d in cases if c in MAIN and not COVERAGE and not FAULT_CYCLES])
    jobs = []
    with cf.ThreadPoolExecutor(JOBS) as pool:
        programs = {k: pool.submit(build_program, k[1], WORK / "directed" / k[0], k[2]) for k in cases}
        programs = {k: v.result() for k, v in programs.items()}
    for (config, src, device), hexfile in programs.items():
        extra = lockstep_args(src)
        modes = dict(MODES)
        for lo, hi in re.findall(r"^// sweep: drsp (\d+) (\d+)$", src.read_text(encoding="utf-8"), re.M):
            for n in range(int(lo), int(hi) + 1):
                modes[f"drsp{n}s"] = (["+imode=0", "+dmode=3", "+drdy=0", f"+drsp={n}"], [1])
        stand_in = config.partition("@")[0] in STAND_IN
        for mode, (plus, seeds) in modes.items():
            for seed in seeds:
                plus = [p for p in plus if not (stand_in and p == "+cycles")]
                for sim in ("verilator", "iverilog"):
                    if (sim, device) not in sims or (sim == "iverilog" and mode not in ("zero", "random")):
                        continue
                    if sim == "iverilog" and seed > 1:
                        continue
                    name = f"{config}/{src.stem}/{mode}{seed}/{sim}"
                    log = WORK / "directed" / config / f"{src.stem}.{mode}{seed}.{sim}.log"
                    jobs.append((name, lambda sim=sim, exe=sims[(sim, device)], h=hexfile, log=log, plus=plus + extra, seed=seed:
                                 run(sim, exe, h, log, plus + (["+rows"] if sim == "verilator" else []), seed)))
    results = run_all(jobs)

    # Hazard rows. A row the test names has to occur in the zero-wait run, unless the table says
    # that it cannot, and in at least one of the runs with wait states.
    bad_rows = 0
    rows = {}
    latency = {}
    for r in results:
        config, test, mode, _ = r.name.split("/")
        if config.partition("@")[0] in STAND_IN:      # what the predictions do to the timing is a matter of chance
            continue
        m = re.search(r"TB rows needed=(\w+) hit=(\w+)", r.text)
        if m:
            e = rows.setdefault((config, test, "zero" if mode == "zero1" else "waits"), [0, 0])
            e[0] |= int(m.group(1), 16)
            e[1] |= int(m.group(2), 16)
        m = re.search(r"TB latency checked=(\d+) situations=(\w+)", r.text)
        if m:
            e = latency.setdefault(config, [0, 0])
            e[0] += int(m.group(1))
            e[1] |= int(m.group(2), 16)
    for (config, test, kind), (need, got) in sorted(rows.items()):
        for row in (r for r in range(32) if need >> r & 1):
            never, free = rows_na(config) if kind == "zero" else (set(), set())
            if row in free:
                continue
            impossible = row in never
            if bool(got >> row & 1) == impossible:
                print(f"ROW  {config}/{test}/{kind}: H{row} " +
                      ("occurred but is listed as impossible" if impossible else "did not occur"))
                bad_rows += 1
    if not args.names:
        for config, (count, got) in sorted(latency.items()):
            for row, text in LATENCY_ROWS.items():
                impossible = row in latency_na(config)
                if bool(got >> row & 1) == impossible:
                    print(f"LATENCY  {config}: " + ("listed as impossible, but it occurred: " if impossible else
                                                    "no interrupt was requested in this situation: ") + text)
                    bad_rows += 1
        print(f"directed: interrupt latency checked {sum(c for c, _ in latency.values())} times in zero-wait runs")
    return summary("directed", results, bad_rows)


# --- riscv-tests ------------------------------------------------------------------------------------
# Not applicable, decided from the test sources (docs/verification.md section 2).
RVTESTS_NA = {"rv32ui": ["ma_data"], "rv32um": [], "rv32mi": ["breakpoint", "pmpaddr", "zicntr"]}
# These use CSRs on which Spike differs by design (section 8.1), so only the tests' own checks count.
RVTESTS_ALONE = {"mcsr": "marchid, mimpid", "instret_overflow": "mcountinhibit"}


def rvtests_sources():
    """(suite, source) of every applicable test."""
    root = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-tests/isa"
    return [(suite, src) for suite, na in RVTESTS_NA.items() for src in sorted((root / suite).glob("*.S")) if src.stem not in na]


def rvtests_program(src, elf):
    """Assembles one test in the suite's own environment; returns the hex file or None."""
    root = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-tests"
    cmd = [PREFIX + "gcc", f"-march={march('full')}", "-mabi=ilp32", "-static", "-mcmodel=medany",
           "-fvisibility=hidden", "-nostdlib", "-nostartfiles", "-Wl,--no-warn-rwx-segments",
           "-I", root / "env/p", "-I", root / "isa/macros/scalar", "-T", root / "env/p/link.ld", src, "-o", elf]
    elf.parent.mkdir(parents=True, exist_ok=True)
    return elf_to_hex(elf) if sh(cmd, elf.with_suffix(".log")) else None


def rvtests(args):
    """rv32ui, rv32um and rv32mi in the suite's own environment, FULL in zero-wait and random timing."""
    configs = args.configs or ["full"]             # or with the target buffer: "btb", "btbx"
    exe = build_sims([("verilator", c) for c in configs])

    def one(config, suite, src, mode, plus, seed):
        elf = WORK / "rvtests" / config / f"{suite}-{src.stem}-{mode}.elf"
        hexfile = rvtests_program(src, elf)
        if hexfile is None:
            return Result("", False, "did not assemble", elf.with_suffix(".log"), "", 0)
        return run("verilator", exe[("verilator", config)], hexfile, elf.with_suffix(".log"), plus + ["+timeout=300000"], seed)

    jobs, tests = [], {}
    for suite, src in rvtests_sources():
        tests[suite] = tests.get(suite, 0) + 1
        alone = ["+nolockstep"] if src.stem in RVTESTS_ALONE else []
        for mode, plus, seed in (("zero", ["+mode=0"], 1), ("random", ["+mode=1"], 7)):
            for config in configs:
                jobs.append((f"{suite}/{src.stem}/{mode}" + (f"/{config}" if len(configs) > 1 else ""),
                             lambda a=(config, suite, src, mode, plus + alone, seed): one(*a)))
    for suite, na in RVTESTS_NA.items():
        print(f"{suite}: {tests[suite]} tests; not applicable: {', '.join(na) or 'none'}")
    print("without lockstep: " + ", ".join(f"{t} ({why})" for t, why in RVTESTS_ALONE.items()))
    return summary("rvtests", run_all(jobs))


# --- Random programs ----------------------------------------------------------------------------------
# Every program runs under each of these timings; the memory seed follows from the program's.
TIMINGS = {
    "zero":  ["+mode=0", "+irqrand"],
    "rand":  ["+mode=1", "+irqrand"],
    "irand": ["+imode=1", "+dmode=0", "+irqrand"],
    "drand": ["+imode=0", "+dmode=1"],
    "dslow": ["+imode=0", "+dmode=3", "+drdy=3", "+drsp=4", "+irqrand"],
}
# The boards a random program runs on in the TINY system: pad delays in 0.1 ns (the round trip of
# "late" is longer than half an SCK period), a flash without quad enable, and memories found in the
# modes another project may have left them in.
BOARDS = {
    "quad":   ["+irqrand"],
    "late":   ["+late", "+pout=250", "+pin=250", "+irqrand"],
    "single": ["+single", "+irqrand"],
    "found":  ["+flash_start=3", "+psram_start=2", "+pout=120", "+pin=120"],
    "rerun":  ["+rerun=SEED", "+irqrand"],         # a reset at some point of a first run
}


def random_program(seed, config, out):
    out.mkdir(parents=True, exist_ok=True)
    src = out / f"r{seed}.S"
    cmd = [sys.executable, "-I", REPO / "scripts/gen_random.py", str(seed), src]
    if params_of(config)["RV32E"]:
        cmd.append("--rv32e")
    if params_of(config)["EXT_M"]:
        cmd.append("--m")
    if params_of(config)["TOP"]:
        cmd.append("--timer")
    if params_of(config)["TOP"] == 2:
        cmd.append("--system")
    subprocess.run(cmd, check=True)
    return build_program(src, out, config)


def seed_range(text):
    a, b = text.split(":")
    return range(int(a), int(b))


def random_suite(args):
    configs = args.configs or MAIN
    configs = [c + d for c in configs for d in ("", "@core")] if not args.configs else configs
    sims = build_sims([("verilator", c) for c in configs])

    def one(config, seed):
        """One program under every timing; the first failure is the result."""
        out = WORK / "random" / config
        hexfile = random_program(seed, config, out)
        total, irqs, traps, results = 0, 0, 0, []
        for i, (name, plus) in enumerate((BOARDS if config in SYSTEMS else TIMINGS).items()):
            r = run("verilator", sims[("verilator", config)], hexfile, out / f"r{seed}.{name}.log",
                    [p.replace("SEED", str(300 + seed * 137 % 9000)) for p in plus], seed * 8 + i + 1)
            total += r.number("records")
            irqs += r.number("interrupts")
            traps += r.number("traps")
            results.append(r)
            if not r.ok:
                r.note = f"timing {name}: {r.note}"
                return r
        last = results[-1]
        last.text = f"records={total} traps={traps} interrupts={irqs}"
        last.note = f"{len(results)} timings, {total} instructions, {traps} exceptions, {irqs} interrupts"
        for r in results:                       # keep the disk small; failures keep everything
            r.log.unlink()
        for f in out.glob(f"r{seed}.*"):
            f.unlink()
        return last

    seeds = seed_range(args.seeds)
    jobs = [(f"{c}/seed{s}", lambda c=c, s=s: one(c, s)) for c in configs for s in seeds]
    print(f"random: seeds {seeds.start} to {seeds.stop - 1}, every memory timing, on {', '.join(configs)}")
    return summary("random", run_all(jobs))


def system_program(name, out):
    """The self-test firmware or a small program of riscv-tests, stored whole in the flash."""
    out.mkdir(parents=True, exist_ok=True)
    elf = out / f"{name}.elf"
    base = [PREFIX + "gcc", f"-march={march('sys1')}", "-mabi=ilp32e", "-mcmodel=medany", "-mno-relax"]
    link = ["-nostartfiles", "-static", "-Wl,--no-warn-rwx-segments", "-Wl,--build-id=none", "-T", REPO / "sw/common/tiny_sys.ld",
            "-Wl,--defsym=COPY_DATA=1", "-Wl,--defsym=tohost=0x03000000", "-o", elf]
    if name == "selftest":
        cmd = base + ["-nostdlib", REPO / "sw/tiny/selftest.S"] + link
    else:
        d = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-tests"
        cmd = base + ["-Os", "-fno-common", "-std=gnu17", "-Wno-implicit-int", "-I", d / "benchmarks/common", "-I", d / "benchmarks" / name,
                      "-I", d / "env", REPO / "sw/tiny/crt0.S", REPO / "sw/bench/small/port.c",
                      *sorted((d / "benchmarks" / name).glob("*.c"))] + link
    if not sh(cmd, out / f"{name}.build.log"):
        raise SystemExit(f"sim.py: building {name} failed, see {out}/{name}.build.log")
    return elf_to_hex(elf, flat=True)


# Runs of the self-test that have to fail, and with which complaint: they check the checkers and
# the limits the documentation states (the round trip early sampling can serve, the lowest clock).
SYSTEM_MUST_FAIL = {
    "spoilt":   (["+noload=300"], r"LOCKSTEP MISMATCH"),
    "far":      (["+pout=250", "+pin=250"], r"LOCKSTEP MISMATCH"),
    "slowclk":  (["+ns=1410"], r"MODEL ERROR .*\[12\]"),
}


def system(args):
    out = WORK / "system"
    configs = args.configs or list(SYSTEMS)
    sims = build_sims([("verilator", c) for c in configs])
    compiled = [] if args.firmware_only else ["median", "towers"]
    programs = {n: system_program(n, out) for n in ["selftest", *compiled]}
    boards = {**BOARDS, "fastclk": ["+ns=200", "+pout=30", "+pin=30", "+irqrand"], "slowclk": ["+ns=1400", "+irqrand"],
              # further modes of the flash that another project may have left behind
              "qpi": ["+flash_start=2", "+flash_wrap"], "qpicont": ["+flash_start=4", "+flash_wrap"],
              "asleep": ["+flash_start=5"], "dual": ["+flash_start=6"], "wrap": ["+flash_wrap"]}
    jobs = []

    def fails(exe, log, plus, pattern):
        r = run("verilator", exe, programs["selftest"], log, ["+irqrand", *plus], 3)
        r.ok, r.note = not r.ok and re.search(pattern, r.text) is not None, "has to fail: " + r.note
        r.text = ""
        return r

    for c in configs:
        exe = sims[("verilator", c)]
        if c.endswith("_real"):
            # From power-up: both memories refuse everything until their own start-up time is over.
            jobs.append((f"{c}/selftest/powerup", lambda e=exe, l=out / f"{c}.powerup.log": run(
                "verilator", e, programs["selftest"], l, ["+irqrand", "+flash_start=0", "+psram_start=0"], 5)))
            continue
        for i, (b, plus) in enumerate(boards.items()):
            jobs.append((f"{c}/selftest/{b}", lambda e=exe, l=out / f"{c}.{b}.log", p=[p.replace("SEED", "7777") for p in plus], s=i + 1:
                         run("verilator", e, programs["selftest"], l, p + ([] if "+irqrand" in p else ["+irqrand"]), s)))
        for name in compiled:
            jobs.append((f"{c}/{name}/quad", lambda e=exe, h=programs[name], l=out / f"{c}.{name}.log": run("verilator", e, h, l, [], 9)))
        for name, (plus, pattern) in SYSTEM_MUST_FAIL.items():
            jobs.append((f"{c}/must_fail/{name}", lambda e=exe, l=out / f"{c}.fail_{name}.log", p=plus, x=pattern: fails(e, l, p, x)))
    results = run_all(jobs)
    for r in results:
        if "/must_fail/" not in r.name and r.ok:
            cycles, retired = r.number("cycles"), r.number("retired")
            print(f"  {r.name:28s} {retired:7d} instructions {cycles:9d} cycles  {cycles / retired:5.1f} per instruction")
    return summary("system", results)


def xsim(args):
    """Same program, same timing, both simulators: every retirement at the same cycle with the
    same values. Icarus starts registers as unknown and drives ignored inputs with unknown
    values, so an unknown value that reaches the architecture shows up here."""
    configs = args.configs or MAIN
    sims = build_sims([(s, c) for c in configs for s in ("verilator", "iverilog")])

    def one(config, seed):
        out = WORK / "xsim" / config
        hexfile = random_program(seed, config, out)
        logs, r = [], None
        for sim in ("verilator", "iverilog"):
            retire = out / f"r{seed}.{sim}.retire"
            r = run(sim, sims[(sim, config)], hexfile, out / f"r{seed}.{sim}.log", ["+mode=1", f"+retire={retire}"], seed)
            if not r.ok:
                return r
            logs.append(retire.read_text())
        if logs[0] != logs[1] or not logs[0]:
            r.ok, r.note = False, "retirement logs differ"
        else:
            r.text = f"records={logs[0].count(chr(10))}"
        return r

    seeds = seed_range(args.seeds)
    return summary("xsim", run_all([(f"{c}/seed{s}", lambda c=c, s=s: one(c, s)) for c in configs for s in seeds]),
                   what="retirements identical in both simulators")


def inject(args):
    """Corrupts the reported result of one record; the run must stop at that record."""
    exe = build_sims([("verilator", "full")])[("verilator", "full")]
    hexfile = random_program(1, "full", WORK / "inject")
    clean = run("verilator", exe, hexfile, WORK / "inject" / "clean.log", ["+mode=1"], 1)
    total = clean.number("records")
    if not clean.ok or total < 100:
        print(f"FAIL inject: the run without a corrupted record: {clean.note}")
        return 1
    bad = 0
    records = [0, 1, total - 1] + sorted(random.Random(1).sample(range(2, total - 1), 17))
    for n in records:
        r = run("verilator", exe, hexfile, WORK / "inject" / f"n{n}.log", ["+mode=1", f"+inject={n}"], 1)
        if r.ok or not re.search(rf"LOCKSTEP MISMATCH at cycle \d+, record {n},", r.text):
            print(f"FAIL inject: record {n} was corrupted and not reported there: {r.log}")
            bad += 1
    print(f"inject: {len(records)} corrupted records, {len(records) - bad} reported at the right place")
    return 1 if bad else 0


def pins(args):
    """The trace port only observes: every output pin, every cycle, is the same without it."""
    configs = args.configs or MAIN
    with cf.ThreadPoolExecutor(2) as pool:
        exes = dict(zip(((c, r) for c in configs for r in (True, False)),
                        pool.map(lambda a: build_sim("verilator", *a), ((c, r) for c in configs for r in (True, False)))))

    def one(config, src, mode, plus):
        out = WORK / "pins" / config
        hexfile = build_program(src, out / mode, config)
        traces, r = [], None
        for rvfi in (True, False):
            trace = out / f"{src.stem}.{mode}.{'rvfi' if rvfi else 'plain'}.pins"
            r = run("verilator", exes[(config, rvfi)], hexfile, trace.with_suffix(".log"), plus + lockstep_args(src) + [f"+pintrace={trace}"], 5)
            if not r.ok:
                return r
            traces.append(trace.read_text())
        if traces[0] != traces[1] or not traces[0]:
            r.ok, r.note = False, "pin traces differ"
        r.text = f"records={traces[0].count(chr(10))}"
        return r

    jobs = [(f"{c}/{s.stem}/{m}", lambda a=(c, s, m, p): one(*a)) for c in configs
            for s in sorted((REPO / "sw/directed").glob("*.S")) if applies(s, c) and device_for(s, c) == c
            for m, p in (("zero", ["+mode=0"]), ("random", ["+mode=1"]))]
    return summary("pins", run_all(jobs), what="cycles with identical pins")


def midreset(args):
    """A reset in the middle of a run leaves nothing behind: afterwards every pin does, cycle by
    cycle, what it does in a run that was never interrupted (section 6, check 3)."""
    configs = args.configs or MAIN
    names = ("h08_muldiv", "h13_csr", "h15_exceptions", "h16_irq_top", "h26_fetch", "counters", "p01_predict")
    pairs = [(s, c) for c in configs for s in ("verilator", "iverilog")]
    with cf.ThreadPoolExecutor(max(1, JOBS // 2)) as pool:
        exes = dict(zip(pairs, pool.map(lambda p: build_sim(*p, rvfi=False), pairs)))

    def one(sim, config, src, mode, plus):
        out = WORK / "midreset" / config
        hexfile = build_program(src, out / f"{sim}.{mode}", config)

        def trace(cycle):
            t = out / f"{src.stem}.{mode}.{sim}.{cycle}.pins"
            r = run(sim, exes[(sim, config)], hexfile, t.with_suffix(".log"), plus + [f"+pintrace={t}"] + ([f"+midreset={cycle}"] if cycle else []), 3)
            text = t.read_text() if t.exists() else ""
            t.unlink(missing_ok=True)
            return r, text
        r, whole = trace(0)
        if not r.ok or not whole:
            return r
        length, cycles = whole.count("\n"), 0
        for i in range(1, 9 if sim == "verilator" else 4):
            r, again = trace(max(2, length * i // 9 + 13 * i % 11))
            if not r.ok:
                return r
            if again != whole:
                r.ok, r.note = False, "the pins differ after the reset"
                return r
            cycles += length
        r.text = f"records={cycles}"
        return r

    jobs = [(f"{c}/{s.stem}/{m}/{sim}", lambda a=(sim, c, s, m, p): one(*a)) for sim, c in pairs
            for s in sorted((REPO / "sw/directed").glob("*.S")) if s.stem in names and applies(s, c) and device_for(s, c) == c
            for m, p in (("zero", ["+mode=0"]), ("random", ["+mode=1"]))]
    return summary("midreset", run_all(jobs), what="cycles after a reset in mid-run with the pins of a fresh run")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    commands = {"directed": directed, "rvtests": rvtests, "random": random_suite, "xsim": xsim, "inject": inject, "pins": pins,
                "midreset": midreset, "system": system}
    for name in commands:
        p = sub.add_parser(name)
        if name == "directed":
            p.add_argument("names", nargs="*")
        if name in ("random", "xsim"):
            p.add_argument("--seeds", default="1:41" if name == "random" else "1:11", help="first:last+1")
        if name == "system":
            p.add_argument("--firmware-only", action="store_true", help="without the compiled programs, which need riscv-tests")
        p.add_argument("--configs", nargs="*")
    p = sub.add_parser("build")
    p.add_argument("configs", nargs="+")
    args = ap.parse_args()
    if args.cmd == "build":
        for (sim, config), exe in build_sims([(s, c) for c in args.configs for s in ("verilator", "iverilog")]).items():
            print(sim, config, exe)
        return 0
    return commands[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
