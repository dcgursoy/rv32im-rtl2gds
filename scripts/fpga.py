#!/usr/bin/env python3
"""The FPGA system: programs, simulation and Vivado builds (fpga/README.md).

  fpga.py selftest                  lint; the self-test program under Verilator, on its own and with the reset
                                    button pressed at different moments. Needs no Vivado and no benchmark sources
  fpga.py coremark --mhz F [--save] the CoreMark image for a clock of F MHz, run to its end under Verilator with
                                    the serial line read bit by bit; --save writes results/fpga/coremark_sim.txt
  fpga.py faults [--save]           the same test on copies of the system with one fault each; all have to fail.
                                    --save writes results/fpga/faults.txt
  fpga.py image PROGRAM --mhz F     only build a memory image (selftest, coremark or freertos) and print its path
  fpga.py run BOARD PROGRAM F       one Vivado build at F MHz
  fpga.py sweep BOARD F... [--save] the CoreMark build at each clock; --save writes results/fpga/BOARD.txt.
                                    With --btb N the core has a branch target buffer of N entries, 0 for none (docs/predictor.md),
                                    and the file is results/predictor/BOARD_btbN.txt
  fpga.py final BOARD F [--save]    both programs at one clock, and the routed self-test netlist simulated with
                                    its delays; --save copies reports and bitstream to results/fpga/BOARD/
  fpga.py all [--save]              every result in results/fpga/, and the sweeps for the target buffer, results/predictor/BOARD_btbN.txt

Vivado is not among the tools that scripts/setup.sh installs. VIVADO names its program, by default the
Windows one of the version in fpga/README.md, called from WSL. Run through scripts/fpga.sh.
"""
import argparse
import collections
import concurrent.futures as cf
import fractions
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

import provenance
import sim

sys.path.insert(0, str(sim.REPO / "fpga/tb"))
import explicit_delays          # noqa: E402

REPO, SRC = sim.REPO, pathlib.Path(os.environ["RVP_SRC"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "fpga"
FPGA, RESULTS = REPO / "fpga", REPO / "results/fpga"
VIVADO = os.environ.get("VIVADO", "/mnt/c/AMDDesignTools/2025.2.1/Vivado/bin/vivado.bat")
BOARD = "arty_a7_35"
PROGRAMS = ("selftest", "coremark", "freertos")
SWEEPS = {"arty_a7_35": [75, 90, 92.5, 95, 97.5, 100, 102.5, 105, 107.5, 110], "nexys_a7_100": [90, 100, 105, 107.5]}      # MHz
PREDICTOR = {n: [100, 102.5, 105, 107.5, 110] for n in (0, 16, 32)}      # entries of the target buffer on BOARD: MHz, the same for each
FINAL_MHZ = 107.5               # the highest clock of the sweep on BOARD that meets timing
CONTROL_NS = 8.0                # period of the 10 ns oscillator in the run that has to fail
VIVADO_JOBS = int(os.environ.get("RVP_VIVADO_JOBS", "1"))      # each takes about 2 GB
RAM_WORDS = 32768
# What the results in results/fpga/ are built from (and nothing else in fpga/: the README quotes them).
SOURCES = ("rtl", "fpga/rtl", "fpga/boards", "fpga/sw", "fpga/tb", "fpga/build.tcl", "sw/bench")
FLAGS = "-O2"
RTL = [REPO / "rtl" / f for f in sim.RTL if f != "rvp_rvfi.sv"]
RTL_FPGA = [FPGA / "rtl" / f"rvp_fpga_{m}.sv" for m in ("ram", "uart_tx", "start", "sys")]


def source_ids():
    return "# git ids of the sources: " + ", ".join(f"{p} {provenance.tree(p)}" for p in SOURCES)


def write_result(path, head, text, sources):
    """Writes a result with the ids that were taken before the run, unless a source has changed since."""
    if source_ids() != sources:
        raise SystemExit(f"fpga.py: a source changed during the run, {path.name} is not written")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"{head}\n{sources}\n{text}\n", newline="\n")


# --- Programs -------------------------------------------------------------------------------------
def iterations(mhz):
    """CoreMark wants at least ten seconds. At 2.37 iterations per second and MHz this is about eleven."""
    return int(-(-26 * mhz // 100) * 100)


def image(program, mhz=0, count=None):
    """Compiles a program and returns its memory image, one line for every word of the RAM."""
    if program == "freertos":
        import freertos             # the kernel test of docs/freertos.md
        return freertos.fpga_image(mhz)
    count = count or iterations(mhz)
    out = WORK / "sw" / (program + (f"_{count}" if program == "coremark" else ""))
    out.mkdir(parents=True, exist_ok=True)
    cc = [sim.PREFIX + "gcc", "-march=rv32im_zicsr_zifencei", "-mabi=ilp32", "-mcmodel=medany", "-mno-relax", *FLAGS.split(),
          "-fno-common", "-ffunction-sections", "-fdata-sections", "-I", FPGA / "sw"]
    files, opts, libs = [FPGA / "sw/start.S"], [], []
    if program == "coremark":
        d, port = SRC / "coremark", REPO / "sw/bench"
        if subprocess.run(["md5sum", "-c", "--quiet", "coremark.md5"], cwd=d, capture_output=True).returncode:
            raise SystemExit("fpga.py: a CoreMark benchmark file is not the original one")
        files += [d / f for f in ("core_list_join.c", "core_main.c", "core_matrix.c", "core_state.c", "core_util.c")]
        files += [port / "coremark/core_portme.c", port / "syscalls.c"]
        opts = ["-I", d, "-I", port / "coremark", "-include", FPGA / "sw/board.h", f"-DITERATIONS={count}", "-DPERFORMANCE_RUN=1",
                f'-DFLAGS_STR="{FLAGS}"', f'-DSTART_MESSAGE="\\nrvp: CoreMark, {count} iterations, about eleven seconds\\n"']
    else:
        files += [FPGA / "sw/selftest.c"]
        opts, libs = ["-Wall", "-Wextra", "-Werror", "-ffreestanding"], ["-nostdlib"]
    objects = []
    for f in files:
        o = out / (f.stem + ".o")
        if not sim.sh([*cc, *([] if f.suffix == ".S" else ["-std=gnu17", *opts]), "-c", f, "-o", o], out / f"{f.stem}.log"):
            raise SystemExit(f"fpga.py: compiling {f.name} failed, see {out}/{f.stem}.log")
        objects.append(o)
    elf = out / f"{program}.elf"
    if not sim.sh([*cc, "-nostartfiles", "-static", *libs, "-Wl,--gc-sections", "-Wl,--no-warn-rwx-segments", "-T", FPGA / "sw/fpga.ld",
                   *objects, "-lgcc", "-o", elf], out / "link.log"):
        raise SystemExit(f"fpga.py: linking {program} failed, see {out}/link.log")
    return ram_image(elf)


def ram_image(elf):
    subprocess.run([sim.PREFIX + "objcopy", "-O", "binary", elf, elf.with_suffix(".bin")], check=True)
    data = elf.with_suffix(".bin").read_bytes()
    data += bytes(4 * RAM_WORDS - len(data))
    hexfile = elf.with_suffix(".hex")
    hexfile.write_text("".join(f"{int.from_bytes(data[i:i + 4], 'little'):08x}\n" for i in range(0, 4 * RAM_WORDS, 4)))
    return hexfile


# --- Simulation -----------------------------------------------------------------------------------
def lint():
    (WORK / "lint").mkdir(parents=True, exist_ok=True)
    log = WORK / "lint/lint.log"
    if not sim.sh(["verilator", "--lint-only", "-Wall", "-Werror-USERERROR", "--top-module", "rvp_fpga_sys", *RTL, *RTL_FPGA], log):
        raise SystemExit(f"fpga.py: lint failed, see {log}\n" + "\n".join(x[:200] for x in log.read_text().splitlines()[1:40] if x.startswith("%")))
    print("fpga lint: clean")


def build_sim(mhz, fault=None):
    """The system and its test bench under Verilator. fault: (name, file, old text, new text)."""
    hz = round(mhz * 1e6)
    out = WORK / "build" / (f"fault_{fault[0]}" if fault else f"{hz}")
    exe = out / "sim"
    files = [*RTL, *RTL_FPGA, REPO / "tb/bus_checker.sv", FPGA / "tb/uart_monitor.sv", FPGA / "tb/tb_fpga_sys.sv"]
    if exe.exists() and exe.stat().st_mtime > sim.newest([*files, pathlib.Path(__file__)]):
        return exe
    shutil.rmtree(out, ignore_errors=True)
    (out / "src").mkdir(parents=True)
    for f in files:
        shutil.copy(f, out / "src" / f.name)
    if fault:
        path = out / "src" / f"rvp_fpga_{fault[1]}.sv"
        text = path.read_text()
        if text.count(fault[2]) != 1:
            raise SystemExit(f"fpga.py: fault {fault[0]} does not fit {path.name} any more")
        path.write_text(text.replace(fault[2], fault[3]))
    cmd = ["verilator", "--binary", "--timing", "--assert", "-DRVP_ASSERT", "-Wno-fatal", "-Werror-USERERROR", "-O3", "--x-assign", "unique",
           "--x-initial", "unique", "--top-module", "tb_fpga_sys", f"-GCLK_HZ={hz}", "-Mdir", "obj", "-o", exe, "-j", "2",
           "-CFLAGS", "-O3", "-MAKEFLAGS", "OPT_FAST=-O3 OPT_SLOW=-O1 OPT_GLOBAL=-O3",       # CoreMark takes 10^9 cycles
           *[f"src/{f.name}" for f in files]]
    if not sim.sh(cmd, out / "build.log", cwd=out) or not exe.exists():
        raise SystemExit(f"fpga.py: building the simulator failed, see {out}/build.log")
    return exe


def simulate(exe, hexfile, name, plus=(), seed=1, timeout=1800):
    log = WORK / "log" / f"{name}.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    start = time.time()
    ended = sim.sh([exe, "+verilator+rand+reset+2", f"+verilator+seed+{seed}", f"+hex={hexfile}", *plus], log, timeout=timeout)
    text = log.read_text(errors="replace")
    verdict = re.search(r"^TB (PASS|FAIL).*", text, re.M)
    bad = re.search(r"Assertion failed|%Error|TB ERROR|FAILED", text)
    ok = ended and bool(verdict) and verdict.group(1) == "PASS" and not bad
    return sim.Result(name, ok, verdict.group(0) if verdict else "no verdict line", log, text, time.time() - start)


def press(exe, hexfile, name, cycle):
    """The self-test with the reset button pressed in one cycle: it has to run again from its first line."""
    r = simulate(exe, hexfile, name, [f"+press={cycle}"], seed=cycle)
    after = r.text.partition("TB button pressed")[2]
    if r.ok and not re.search(r"rvp self-test, clock.*self-test passed", after, re.S):
        r.ok, r.note = False, "the program did not start again"
    return r


# One fault each, in the files of fpga/rtl/: name, file, what it says, what it says with the fault.
FAULTS = [
    ("lanes_2_3_swapped", "ram", "if (b_we_i[i])", "if (b_we_i[i < 2 ? i : 5 - i])"),
    ("top_address_bit_stuck", "sys", ".b_addr_i (dmem_req_addr[AW+1:2])", ".b_addr_i ({1'b0, dmem_req_addr[AW:2]})"),
    ("ram_decoded_twice", "sys", "(dmem_req_addr[31:AW+2] == (30-AW)'(32'h8000_0000 >> (AW + 2)))", "(dmem_req_addr[31:AW+3] == (29-AW)'(32'h8000_0000 >> (AW + 3)))"),
    ("no_fetch_fault", "sys", "imem_rsp_err   <= !i_ram;", "imem_rsp_err   <= 1'b0;"),
    ("no_data_fault", "sys", "dmem_rsp_err   <= !d_ram && !d_dev;", "dmem_rsp_err   <= 1'b0;"),
    ("led_3_stuck", "sys", "led_q <= dmem_req_wdata[3:0];", "led_q <= {1'b0, dmem_req_wdata[2:0]};"),
    ("baud_rate_1_5_percent_off", "sys", "((CLK_HZ + BAUD / 2) / BAUD)", "((CLK_HZ + BAUD / 2) / BAUD + 10)"),
    ("no_stop_bit", "uart_tx", "bits_q  <= 4'd10;", "bits_q  <= 4'd9;"),
    ("busy_bit_missing", "sys", "{31'd0, tx_busy}", "32'd0"),
    ("button_ignored", "start", "{sync_q[0], run_i}", "{sync_q[0], 1'b1}"),
    ("reset_before_the_bus_stops", "start", "rst_q    <= |dly_q;", "rst_q    <= dly_q[0];"),
    ("bus_starts_in_reset", "start", "bus_on_q <= &dly_q;", "bus_on_q <= |dly_q;"),
    ("ram_enabled_in_reset", "sys", ".a_en_i   (bus_on)", ".a_en_i   (1'b1)"),
]


def faults(args):
    """Shows that the self-test and its test bench can fail: every faulty system has to be noticed."""
    sources, hexfile = source_ids(), image("selftest")
    good = simulate(build_sim(75), hexfile, "selftest")
    if not good.ok:
        raise SystemExit("fpga.py: the self-test fails without a fault")
    length = good.number("cycles")

    def one(fault):
        exe = build_sim(75, fault)
        r = simulate(exe, hexfile, f"fault_{fault[0]}")
        if not r.ok or "self-test passed" not in r.text:
            how = re.findall(r"check \d+ FAILED|TB ERROR.*|unexpected trap|.*Assertion failed.*", r.text)
            note = "ended without the message of the program" if r.ok else r.note
            return fault[0], "the plain run", how[0] if how else note
        for cycle in (length // 7, length // 2, length + 5000):
            r = press(exe, hexfile, f"fault_{fault[0]}_press", cycle)
            if not r.ok:
                how = re.findall(r"check \d+ FAILED|TB ERROR.*|.*Assertion failed.*", r.text)
                return fault[0], f"the button in cycle {cycle}", how[0] if how else r.note
        return fault[0], None, "NOT NOTICED"
    with cf.ThreadPoolExecutor(max(1, sim.JOBS // 2)) as pool:
        found = list(pool.map(one, FAULTS))
    missed = sum(by is None for _, by, _ in found)
    lines = [f"  {name:27} {'noticed by ' + by if by else 'MISSED':34} {how[:110]}" for name, by, how in found]
    lines.append(f"{len(found)} faults, {len(found) - missed} noticed, {missed} missed")
    print("\n".join(lines))
    if args.save:
        write_result(RESULTS / "faults.txt", "# Written by scripts/fpga.py. The self-test on copies of the FPGA system with one fault each (fpga/README.md).",
                     "\n".join(lines), sources)
    return 1 if missed else 0


def selftest(args):
    lint()
    exe, hexfile = build_sim(75), image("selftest")
    whole = simulate(exe, hexfile, "selftest")
    if not whole.ok or "self-test passed" not in whole.text:
        print(f"FAIL selftest: {whole.note}\n     log: {whole.log}")
        return 1
    length = whole.number("cycles")
    # The button at 23 moments spread over the run and twice after its end.
    presses = [length * i // 24 + 37 * i % 101 for i in range(1, 25)] + [length + 5000]

    def pressed(cycle):
        return press(exe, hexfile, f"selftest_press_{cycle}", cycle)
    with cf.ThreadPoolExecutor(sim.JOBS) as pool:
        results = list(pool.map(pressed, presses))
    for r in results:
        if not r.ok:
            print(f"FAIL {r.name}: {r.note}\n     log: {r.log}")
    failed = sum(not r.ok for r in results)
    print(f"fpga selftest: {1 + len(results)} runs, {failed} failed, {length} cycles each, {len(results)} with the reset button pressed in mid-run or after the end")
    return 1 if failed else 0


def coremark_values(text):
    get = {"cycles": r"Total ticks\s*: (\d+)", "iterations": r"^Iterations\s*: (\d+)", "seconds": r"Total time \(secs\)\s*: ([\d.]+)",
           "per second": r"Iterations/Sec\s*: ([\d.]+)"}
    found = {k: re.search(p, text, re.M) for k, p in get.items()}
    return {k: float(m.group(1)) for k, m in found.items() if m}


def coremark(args):
    import bench
    sources, exe, hexfile = source_ids(), build_sim(args.mhz), image("coremark", args.mhz)
    n = iterations(args.mhz)
    r = simulate(exe, hexfile, f"coremark_{args.mhz:g}", ["+timeout=3000000000"], timeout=7200)
    v = coremark_values(r.text)
    ok = r.ok and bench.coremark_ok(r.text) and "Correct operation validated" in r.text and len(v) == 4 and v["iterations"] == n
    print(r.text[r.text.find("\n") + 1:])
    if not ok:
        print(f"fpga coremark: NOT VALID, {r.note}, log: {r.log}")
        return 1
    recorded = re.search(r"-O2\n\s+\d+ cycles, (\d+) per iteration", (REPO / "results/bench/scores.txt").read_text())
    per = v["cycles"] / n
    lines = [f"CoreMark 1.0, {n} iterations, 2000 bytes, {FLAGS}, clock {args.mhz:g} MHz",
             f"  {v['cycles']:.0f} cycles, {v['seconds']:.2f} s at this clock, {per:.0f} cycles per iteration",
             f"  {v['per second']:.2f} iterations per second, {v['per second'] / args.mhz:.2f} CoreMark/MHz",
             f"  the core alone with one-cycle memories: {recorded.group(1)} cycles per iteration (results/bench/scores.txt)",
             "  checksums right, validated by the benchmark itself, read from the serial line at 115,200 baud"]
    print("\n".join(lines) + f"\n  [{r.seconds:.0f} s]")
    if args.save:
        write_result(RESULTS / "coremark_sim.txt",
                     "# Written by scripts/fpga.py. The memory image of the FPGA build, simulated with Verilator from the RTL (fpga/README.md).\n"
                     "# Not measured on a board; not certified by EEMBC.", "\n".join(lines), sources)
    return 0


# --- Vivado ---------------------------------------------------------------------------------------
def clock(mhz):
    """MMCM settings for 100 MHz * mult8 / div8: the highest oscillator frequency up to 1200 MHz that gives
    the clock exactly, because it has the least jitter."""
    want = fractions.Fraction(str(mhz)) / 100
    for mult8 in range(96, 47, -1):
        div8 = mult8 / want
        if div8.denominator == 1 and 16 <= div8 <= 1024:
            return mult8, int(div8)
    raise SystemExit(f"fpga.py: the clock generator cannot make {mhz:g} MHz exactly")


def windows(path):
    return subprocess.run(["wslpath", "-m", str(path)], capture_output=True, text=True, check=True).stdout.strip()


def vivado_work():
    """Vivado needs a folder on a drive that it can see. Not in the repository: a run is about 100 MB."""
    if "RVP_VIVADO_WORK" in os.environ:
        return pathlib.Path(os.environ["RVP_VIVADO_WORK"])
    if not VIVADO.endswith(".bat"):
        return WORK / "vivado"
    temp = subprocess.run(["cmd.exe", "/c", "echo %TEMP%"], capture_output=True, text=True, cwd="/mnt/c", check=True).stdout.strip()
    return pathlib.Path(subprocess.run(["wslpath", "-u", temp], capture_output=True, text=True, check=True).stdout.strip()) / "rvp-fpga"


def place(path):
    return windows(path) if VIVADO.endswith(".bat") else str(path)


def vivado(tool, *args):
    """The command line for a program next to vivado.bat. Windows runs a .bat file only through its shell."""
    path = pathlib.Path(VIVADO).parent / (tool + pathlib.Path(VIVADO).suffix)
    return ["cmd.exe", "/c", windows(path).replace("/", "\\"), *args] if VIVADO.endswith(".bat") else [path, *args]


image_lock = threading.Lock()


def build_inputs(board, words, *settings):
    """A hash of everything that a build reads. Vivado gives the same layout for the same input."""
    names = [FPGA / "build.tcl", FPGA / "boards" / f"{board}.xdc", FPGA / "boards/timing.xdc", *RTL, *RTL_FPGA, FPGA / "rtl/rvp_fpga_top.sv"]
    text = f"{VIVADO} {settings} " + "".join(hashlib.sha256(data).hexdigest() for data in [*(f.read_bytes() for f in names), words])
    return hashlib.sha256(text.encode()).hexdigest()


def implement(board, program, mhz, netlist=False, threads=4, btb=None):
    """One run from the sources to the bitstream, or the finished run if there is one with the same inputs.
    Returns its directory and its summary."""
    mult8, div8 = clock(mhz)
    out = vivado_work() / (f"{board}_{program}_{mhz:g}" + (f"_btb{btb}" if btb is not None else ""))
    with image_lock:                    # builds at two clocks can share an image
        words = image(program, mhz).read_bytes()
    inputs = build_inputs(board, words, mult8, div8, threads, *([btb] if btb is not None else []))
    done = out / "inputs.txt"           # written last
    if done.exists() and done.read_text() == inputs and (not netlist or (out / "netlist.v").exists()):
        s = dict(line.split(" ", 1) for line in (out / "summary.txt").read_text().splitlines())
        print(f"{out.name}: the finished run with the same inputs, {'met' if s['met'] == '1' else 'MISSED'}, setup {s['setup_slack_ns']} ns", flush=True)
        return out, s
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    hexfile = out / "image.hex"
    hexfile.write_bytes(words)
    start = time.time()
    ok = sim.sh(vivado("vivado", "-mode", "batch", "-nojournal", "-log", "vivado.log", "-source", place(FPGA / "build.tcl"), "-tclargs", "board", board,
                 "hex", place(hexfile), "out", place(out), "mult8", mult8, "div8", div8, "netlist", int(netlist), "threads", threads, "btb", btb or 0),
                out / "console.log", timeout=7200, cwd=out)
    text = (out / "console.log").read_text(errors="replace")
    if not ok or "BUILD DONE" not in text:
        lines = [x for x in text.splitlines() if re.match(r"ERROR|BUILD ERROR|CRITICAL", x)]
        raise SystemExit(f"fpga.py: {out.name} failed, see {out}/console.log\n" + "\n".join(lines[:20]))
    s = dict(line.split(" ", 1) for line in (out / "summary.txt").read_text().splitlines())
    print(f"{out.name}: {'met' if s['met'] == '1' else 'MISSED'}, setup {s['setup_slack_ns']} ns, hold {s['hold_slack_ns']} ns, "
          f"{s['luts']} LUTs, {s['flops']} flops [{time.time() - start:.0f} s]", flush=True)
    done.write_text(inputs)
    return out, s


def sweep(args):
    """The CoreMark build at several clocks."""
    sources = source_ids()
    with cf.ThreadPoolExecutor(VIVADO_JOBS) as pool:
        runs = [s for _, s in pool.map(lambda f: implement(args.board, "coremark", f, btb=args.btb), sorted(args.mhz))]
    lines = [f"{'MHz':>6} {'timing':7} {'setup':>7} {'hold':>7} {'pulse':>7} {'LUTs':>5} {'flops':>5} {'path':>7} {'logic':>7} levels  slowest path (setup, hold, pulse, path and its logic part in ns)"]
    for s in runs:
        lines.append(f"{float(s['clock_mhz']):6g} {'met' if s['met'] == '1' else 'MISSED':7} {s['setup_slack_ns']:>7} {s['hold_slack_ns']:>7} {s['pulse_width_slack_ns']:>7} "
                     f"{s['luts'].split()[0]:>5} {s['flops'].split()[0]:>5} "
                     f"{s['slowest_path_ns']:>7} {s['slowest_path_logic_ns']:>7} {s['slowest_path_levels']:>6}  {s['slowest_path_from']} to {s['slowest_path_to']}")
    met = [s for s in runs if s["met"] == "1"]
    if met:
        best = met[-1]
        above = [float(s["clock_mhz"]) for s in runs if float(s["clock_mhz"]) > float(best["clock_mhz"])]
        lines += [f"highest of these clocks that meets timing: {float(best['clock_mhz']):g} MHz, " + (f"next one tried: {above[0]:g} MHz, missed" if above else "no higher one was tried"),
                  f"its size: {best['luts']} LUTs, {best['flops']} flops, {best['bram36']} block RAMs, {best['dsp']} DSPs"]
    else:
        lines.append("none of these clocks meets timing")
    print("\n".join(lines))
    if args.save:
        write_result(REPO / f"results/predictor/{args.board}_btb{args.btb}.txt" if args.btb is not None else RESULTS / f"{args.board}.txt",
                     f"# Written by scripts/fpga.py. The FPGA system with the CoreMark image on {args.board} ({runs[0]['part']}), Vivado {runs[0]['vivado']},\n"
                     "# placed and routed once at each clock. Timing analysis at the slow and the fast corner of the part, not a measurement on a board."
                     + (f"\n# With a branch target buffer of {args.btb} entries." if args.btb else "\n# Without a branch target buffer, from the RTL that can have one." if args.btb == 0 else ""),
                     "\n".join(lines), sources)
    return 0


def timing_simulation(out, corner, half=5.0, limit_us=0):
    """The routed netlist with its delays in Vivado's simulator, until the program ends or, if limit_us is given, until then.
    half is half the period of the board's oscillator in ns.
    Returns what is wrong (nothing if the program passed), the output, the timing violations at bus pins of block RAMs by pin,
    those of all other checks (model, cell, time), and what the conversion of the netlist treated."""
    run = out / (f"sim_{corner}" if half == 5.0 else f"sim_{corner}_half{half:g}")
    shutil.rmtree(run, ignore_errors=True)
    run.mkdir()
    glbl = pathlib.Path(VIVADO).parents[2] / "data/verilog/src/glbl.v"
    benches = [f"{m}.sv" for m in ("rvp_bus_pins", "rvp_carry4", "uart_monitor", "tb_fpga_top")]
    for f in (glbl, *(FPGA / "tb" / b for b in benches)):
        shutil.copy(f, run / f.name)
    netlist, sdf, treated = explicit_delays.convert((out / "netlist.v").read_text(), (out / f"netlist_{corner}.sdf").read_text(), corner == "slow")
    (run / "netlist.v").write_text(netlist)
    (run / "netlist.sdf").write_text(sdf)
    delay = "max" if corner == "slow" else "min"
    # In a file, because a Windows .bat file takes the "=" on its command line for a space.
    # The pulse options are those of Vivado's own simulations with delays. Without the two "_e" ones the simulator
    # turns short pulses into unknown values.
    (run / "xelab.opt").write_text(f"-L simprims_ver -{delay}delay -sdf{delay} /tb_fpga_top/dut=netlist.sdf\n"
                                   "-transport_int_delays -pulse_r 0 -pulse_int_r 0 -pulse_e 0 -pulse_int_e 0 -s routed\n")
    (run / "xsim.opt").write_text(f"-runall -testplusarg half={half} -testplusarg limit_us={limit_us}\n")
    steps = [("xvlog", "netlist.v", "glbl.v"), ("xvlog", "-sv", *benches), ("xelab", "-f", "xelab.opt", "tb_fpga_top", "glbl"),
             ("xsim", "routed", "-file", "xsim.opt")]
    text, start = "", time.time()
    for i, (tool, *rest) in enumerate(steps):
        log = run / f"step{i}_{tool}.log"
        ok = sim.sh(vivado(tool, *rest), log, timeout=36000, cwd=run)
        text = log.read_text(errors="replace")
        if not ok or re.search(r"^ERROR", text, re.M):
            raise SystemExit(f"fpga.py: {tool} failed, see {log}")
        # A cell of the delay file that is not in the netlist gives a warning and nothing else.
        if tool == "xelab" and (text.count("SDF backannotation was successful") != 1 or re.search(r"WARNING|FATAL", text)):
            raise SystemExit(f"fpga.py: the delays were not taken over completely, see {log}")
    pins = collections.Counter(re.findall(r"^TB: timing violation in \S+/(\w+)/pins", text, re.M))
    # The simulator prints most of these twice.
    others = set(re.findall(r'/(\w+)\.v" Line \d+: Timing violation in scope (.+?)/TChk\S* at time (\d+)', text))
    wrong = []
    if limit_us:
        if f"TB: stopped after {limit_us} us" not in text:
            wrong.append(f"it did not reach {limit_us} us")
    else:
        if not re.search(r"^TB PASS", text, re.M) or "self-test passed" not in text:
            wrong.append("the program did not pass")
        if pins or others or re.search("violation", text, re.I):
            wrong.append(f"timing violations at {sum(pins.values())} block RAM pins and {len(others)} others")
        if re.search(r"warning|error|fail|fatal|collision", text, re.I):
            wrong.append("there are warnings or errors")
    print(f"{out.name}, {run.name}: {'; '.join(wrong) or 'as it should be'}, violations at block RAM pins {dict(pins)}, others {len(others)} [{time.time() - start:.0f} s], {log}", flush=True)
    return wrong, text, pins, others, treated


REPORTS = ["summary.txt", "timing.rpt", "utilization_hier.rpt", "drc.rpt", "methodology.rpt"]


def final(args):
    """Both programs at one clock. The self-test netlist is simulated with the delays of both corners, and once with a clock
    that is too fast: the checks have to notice that, at flops and at both ports of the block RAMs."""
    sources = source_ids()
    with cf.ThreadPoolExecutor(VIVADO_JOBS) as pool:
        test = pool.submit(implement, args.board, "selftest", args.mhz, True)
        mark = pool.submit(implement, args.board, "coremark", args.mhz)
        (test_dir, test_sum), (mark_dir, mark_sum) = test.result(), mark.result()
    if "0" in (test_sum["met"], mark_sum["met"]):
        print(f"fpga final: {args.mhz:g} MHz is not met")
        return 1
    with cf.ThreadPoolExecutor(3) as pool:
        runs = {c: pool.submit(timing_simulation, test_dir, c) for c in ("slow", "fast")}
        control = pool.submit(timing_simulation, test_dir, "slow", half=CONTROL_NS / 2, limit_us=300)
        wrong, _, pins, others, treated = control.result()
        sims = {c: r.result() for c, r in runs.items()}
    flops = {(cell, when) for model, cell, when in others if model.startswith("FD")}
    if wrong or not (flops and pins["ADDRARDADDR"] and pins["ADDRBWRADDR"]):
        print("fpga final: the run with the clock that is too fast does not show that the checks work")
        return 1
    if any(run[0] for run in sims.values()):
        print("fpga final: the routed netlist did not pass")
        return 1
    if args.save:
        lines = []
        for corner, (_, text, *_) in sims.items():
            lines += [f"{corner} corner: passed, no timing violation; {re.search(r'^TB PASS (.*)', text, re.M).group(1).strip()}"]
            lines += [f"  {x}" for x in text.splitlines() if re.match(r"rvp self-test|check|self-test", x)]
        lines.append(f"control, slow corner, clock {10 / CONTROL_NS - 1:.0%} too fast, first 300 us: violations as it should be, {len(flops)} at {len({cell for cell, _ in flops})} flops "
                     f"and {sum(pins.values())} at the bus pins of block RAMs")
        lines.append(f"moved from the delay file into the netlist (fpga/tb/explicit_delays.py): {treated['wires']} wires, {treated['paths']} paths of carry chains; "
                     f"corrected: {treated['outputs']} outputs on buses, {treated['resets']} reset checks")
        if source_ids() != sources:
            raise SystemExit("fpga.py: a source changed during the run, nothing is written")
        out = RESULTS / args.board
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir(parents=True)
        for f in REPORTS:
            # Without the lines that name the machine and its folders.
            text = [x for x in (mark_dir / f).read_text().splitlines() if not re.match(r"\|\s*(Host|Command|User Name)\b", x)]
            (out / f).write_text("\n".join(x.rstrip() for x in text) + "\n", newline="\n")
        shutil.copy(test_dir / "rvp.bit", out / "selftest.bit")
        write_result(out / "routed_simulation.txt",
                     f"# Written by scripts/fpga.py. The routed self-test build ({args.board}, {args.mhz:g} MHz) in Vivado's simulator, with the delays\n"
                     "# that Vivado extracted from the layout, and with setup and hold checks at the flops and the block RAMs.\n"
                     "# Not a measurement on a board.", "\n".join(lines), sources)
    return 0


def everything(args):
    """The recorded results, in the order in which they depend on each other."""
    for board, clocks in SWEEPS.items():
        if sweep(argparse.Namespace(board=board, mhz=clocks, btb=None, save=args.save)):
            return 1
    for entries, clocks in PREDICTOR.items():
        if sweep(argparse.Namespace(board=BOARD, mhz=clocks, btb=entries, save=args.save)):
            return 1
    f = FINAL_MHZ
    return faults(args) or final(argparse.Namespace(board=BOARD, mhz=f, save=args.save)) or coremark(argparse.Namespace(mhz=f, save=args.save))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("selftest")
    p = sub.add_parser("faults")
    p.add_argument("--save", action="store_true")
    p = sub.add_parser("coremark")
    p.add_argument("--mhz", type=float, required=True)
    p.add_argument("--save", action="store_true")
    p = sub.add_parser("image")
    p.add_argument("program", choices=PROGRAMS)
    p.add_argument("--mhz", type=float, default=75)
    p = sub.add_parser("sweep")
    p.add_argument("board")
    p.add_argument("mhz", type=float, nargs="+")
    p.add_argument("--btb", type=int, metavar="N")
    p.add_argument("--save", action="store_true")
    p = sub.add_parser("final")
    p.add_argument("board")
    p.add_argument("mhz", type=float)
    p.add_argument("--save", action="store_true")
    p = sub.add_parser("all")
    p.add_argument("--save", action="store_true")
    p = sub.add_parser("run")
    p.add_argument("board")
    p.add_argument("program", choices=PROGRAMS)
    p.add_argument("mhz", type=float)
    p.add_argument("--netlist", action="store_true")
    args = ap.parse_args()
    if args.cmd == "image":
        print(image(args.program, args.mhz))
        return 0
    if args.cmd == "run":
        out, s = implement(args.board, args.program, args.mhz, args.netlist)
        print(place(out / "rvp.bit") if s["met"] == "1" else "no bitstream: the clock is missed")
        return 0 if s["met"] == "1" else 1
    return {"selftest": selftest, "faults": faults, "coremark": coremark, "sweep": sweep, "final": final, "all": everything}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
