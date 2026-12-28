#!/usr/bin/env python3
"""FreeRTOS on the unchanged core, in simulation (docs/freertos.md).

  freertos.py quick             the kernel test once, in lockstep with Spike; a minute, part of CI
  freertos.py lockstep [--save] the kernel test and the standard test tasks of the FreeRTOS distribution on FULL, in
                                lockstep with Spike, with several tick lengths and memory timings
  freertos.py fpga [--save]     the kernel test on the FPGA system at the clock of its final build
  freertos.py faults [--save]   one fault at a time in the port, the timer or the core: which ones the kernel test
                                notices on its own; the others have to be found by the lockstep checker
  freertos.py all [--save]      all of them; --save writes results/freertos/

The kernel and the standard tasks are used as they are, at the commits in scripts/versions.env
(scripts/setup.sh freertos). Run through scripts/freertos.sh.
"""
import argparse
import concurrent.futures as cf
import os
import pathlib
import re
import shutil
import subprocess
import sys

import provenance
import sim
from props import MUTANTS

REPO, SRC = sim.REPO, pathlib.Path(os.environ["RVP_SRC"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "freertos"
APP, RESULTS = REPO / "sw/freertos", REPO / "results/freertos"
KERNEL, DEMO = SRC / "freertos-kernel", SRC / "freertos-demo/FreeRTOS/Demo/Common"
PORT = "portable/GCC/RISC-V"
FLAGS = "-O2"
PROOFS = "results/formal/props_mutants.txt"
SOURCES = ("rtl", "tb", "sw/freertos", "sw/bench", "scripts/freertos.py", "scripts/versions.env")
SOURCES_FPGA = (*SOURCES, "fpga/rtl", "fpga/sw", "fpga/tb")
SOURCES_FAULTS = (*SOURCES, "scripts/props.py", PROOFS)
sim.RUN_TIMEOUT = 7200
QUICK_HZ = 5_000_000            # 5,000 cycles in a tick, for the single run in CI and for the faults

# For each program: name of the run, tick in cycles, memory timing (docs/spec.md section 8.2) and seed. The ticks are
# short, so that interrupts are frequent; with slow memories they have to be longer, because the kernel needs time too.
KERNEL_RUNS = [
    ("zero", 10000, ["+mode=0"], 1),
    ("zero, short tick", 2000, ["+mode=0"], 1),
    ("random 1", 10000, ["+mode=1"], 1),
    ("random 2", 10000, ["+mode=1"], 2),
    ("random 3", 7919, ["+mode=1"], 3),
    ("fixed 1+2", 10007, ["+mode=3", "+rdy=1", "+rsp=2"], 1),
    ("slow data", 20011, ["+imode=0", "+dmode=3", "+drdy=3", "+drsp=4"], 1),
    ("slow", 50000, ["+mode=2"], 1),
]
# One of the standard modules needs up to 24 million cycles for its first pass, and about twice that with random wait
# states. A round is 3,000 ticks (docs/freertos.md).
STANDARD_RUNS = [
    ("zero", 10000, ["+mode=0"], 1),
    ("random 1", 30011, ["+mode=1"], 1),
]
RUNS = {"kernel_test": KERNEL_RUNS, "standard_tasks": STANDARD_RUNS}
# The standard test tasks, from Demo/Common/Minimal of the distribution.
MODULES = ("AbortDelay", "BlockQ", "EventGroupsDemo", "GenQTest", "IntSemTest", "MessageBufferDemo", "PollQ", "QPeek", "QueueOverwrite", "QueueSet",
           "QueueSetPolling", "StaticAllocation", "StreamBufferDemo", "StreamBufferInterrupt", "TaskNotify", "TaskNotifyArray", "TimerDemo", "blocktim",
           "countsem", "death", "dynamic", "integer", "recmutex", "semtest")


def head(what, sources):
    kernel = re.search(r"tskKERNEL_VERSION_NUMBER\s+\"(\S+)\"", (KERNEL / "include/task.h").read_text()).group(1)
    return (f"# Written by scripts/freertos.py. {what}\n# FreeRTOS {kernel}, commit {pinned(KERNEL, 'KERNEL')}, test tasks of the distribution, commit "
            f"{pinned(SRC / 'freertos-demo', 'DEMO')}; GCC flags {FLAGS}. Simulated, not measured on a board.\n"
            f"# git ids of the sources: " + ", ".join(f"{p} {provenance.tree(p)}" for p in sources))


def pinned(path, name):
    """The commit of a checkout, which has to be the one in versions.env, without any change to its files."""
    def git(*args):
        return subprocess.run(["git", "-C", str(path), *args], capture_output=True, text=True, check=True).stdout.strip()
    want = re.search(rf"^FREERTOS_{name}_COMMIT=(\w+)", (REPO / "scripts/versions.env").read_text(encoding="utf-8"), re.M).group(1)
    if git("rev-parse", "HEAD") != want or git("status", "--porcelain"):
        raise SystemExit(f"freertos.py: {path} is not the unchanged commit {want[:12]}: undo what git status shows there, then scripts/setup.sh --force freertos")
    return want[:12]


def save(name, before, what, sources, lines):
    """Writes a result, unless a source has changed since the run began."""
    if head(what, sources) != before:
        raise SystemExit(f"freertos.py: a source changed during the run, {name} is not written")
    RESULTS.mkdir(parents=True, exist_ok=True)
    (RESULTS / name).write_text(before + "\n" + "\n".join(lines) + "\n", newline="\n")


# --- Programs -------------------------------------------------------------------------------------
def compile_program(name, cpu_hz, heap, board=False, change=None):
    """Returns the ELF file. board: for the FPGA system. change: (file, old text, new text), a fault."""
    out = WORK / "sw" / f"{name}_{cpu_hz}{'_board' if board else ''}{'_' + change[0] if change else ''}"
    shutil.rmtree(out, ignore_errors=True)
    (out / "src").mkdir(parents=True)
    modules = MODULES if name == "standard_tasks" else ()
    # Everything is compiled from copies, so that a fault can be put into any file.
    files = [*APP.glob("*.[chS]"), *(KERNEL / "include").glob("*.h"), *(KERNEL / PORT).glob("*.[chS]"), KERNEL / "portable/MemMang/heap_4.c",
             KERNEL / PORT / "chip_specific_extensions/RISCV_MTIME_CLINT_no_extensions/freertos_risc_v_chip_specific_extensions.h",
             *(KERNEL / f"{m}.c" for m in ("tasks", "queue", "list", "timers", "event_groups", "stream_buffer")),
             *(DEMO / "Minimal" / f"{m}.c" for m in modules)]
    for f in files:
        shutil.copy(f, out / "src" / f.name)
    if change:
        f = out / "src" / change[1]
        text = f.read_text()
        if text.count(change[2]) != 1:
            raise SystemExit(f"freertos.py: fault {change[0]} does not fit {change[1]} any more")
        f.write_text(text.replace(change[2], change[3]))
    start, ld = (REPO / "fpga/sw/start.S", REPO / "fpga/sw/fpga.ld") if board else (REPO / "sw/bench/crt0.S", REPO / "sw/bench/bench.ld")
    cc = [sim.PREFIX + "gcc", "-march=rv32im_zicsr_zifencei", "-mabi=ilp32", "-mcmodel=medany", "-mno-relax", *FLAGS.split(), "-fno-common",
          "-ffunction-sections", "-fdata-sections", f"-DCPU_HZ={cpu_hz}", f"-DHEAP_BYTES={heap}", "-I", out / "src", "-I", REPO / "fpga/sw"]
    c = ["-std=gnu17", "-Wall", "-Wextra", *(["-include", REPO / "fpga/sw/board.h"] if board else [])]
    cc += ["-DSTANDARD_TASKS", "-I", DEMO / "include"] if modules else []
    names = ["kernel_test.c", "helpers.S"] if name == "kernel_test" else ["standard_tasks.c", *(f"{m}.c" for m in modules)]
    units = [start, *(out / "src" / f for f in (*names, "platform.c", "heap_4.c", "tasks.c", "queue.c", "list.c", "timers.c", "event_groups.c",
                                                 "stream_buffer.c", "port.c", "portASM.S"))]
    objects = []
    for f in units:
        o = out / f"{f.stem}.o"
        own = ["-Werror"] if f.suffix == ".c" and (APP / f.name).exists() else []
        if not sim.sh([*cc, *(c if f.suffix == ".c" else []), *own, "-c", f, "-o", o], out / f"{f.stem}.log"):
            raise SystemExit(f"freertos.py: compiling {f.name} failed, see {out}/{f.stem}.log")
        objects.append(o)
    elf = out / f"{name}.elf"
    if not sim.sh([*cc, "-nostartfiles", "-static", "-Wl,--gc-sections", "-Wl,--no-warn-rwx-segments", "-T", ld,
                   "-Wl,--defsym=TEXT_ORIGIN=0x80000000", *objects, "-o", elf], out / "link.log"):
        raise SystemExit(f"freertos.py: linking {name} failed, see {out}/link.log")
    return elf


def program(name, cpu_hz, change=None):
    return sim.elf_to_hex(compile_program(name, cpu_hz, 16384 if name == "kernel_test" else 262144, change=change))


# --- Runs -----------------------------------------------------------------------------------------
def simulate(exe, hexfile, log, plus, seed=1, timeout=400_000_000):
    return sim.run("verilator", exe, hexfile, WORK / "log" / f"{log}.log", [*plus, f"+timeout={timeout}"], seed)


def without_checker(text):
    """The output without the lines of the latency checker, which can stand in the middle of a line of the program."""
    return re.sub(r"irq_latency: .*\n", "", text)


def said(text):
    """What the program printed."""
    return [x for x in without_checker(text).splitlines() if x.strip() and not re.match(r"^(TB |\$ |- |LOCKSTEP |COV|ROW)", x)]


def passed(r, message):
    if r.ok and message not in without_checker(r.text):
        r.ok, r.note = False, "ended without the message of the program"
    return r


PROGRAMS = {"kernel_test": "kernel test passed", "standard_tasks": "standard tasks passed"}


def quick(args):
    r = passed(simulate(sim.build_sim("verilator", "full"), program("kernel_test", QUICK_HZ), "quick", ["+mode=0"]), PROGRAMS["kernel_test"])
    print("\n".join(said(r.text)))
    if not r.ok:
        print(f"FAIL kernel_test: {r.note}\n     log: {r.log}")
    print(f"freertos: 1 run, {int(not r.ok)} failed, {r.number('records')} instructions compared with Spike, {r.number('interrupts')} interrupts")
    return int(not r.ok)


def lockstep(args):
    what = "The kernel test and FreeRTOS's standard test tasks on rvp_full_top, every instruction compared with Spike."
    before = head(what, SOURCES)
    exe = sim.build_sim("verilator", "full")
    images = {(name, tick): program(name, tick * 1000) for name, runs in RUNS.items() for tick in {r[1] for r in runs}}
    jobs = []
    for name, runs in RUNS.items():
        for label, tick, plus, seed in runs:
            log = f"{name}.{re.sub(r'[^a-z0-9]+', '_', label)}"
            jobs.append((f"{name}/{label}", lambda h=images[name, tick], n=name, a=log, p=plus, s=seed: passed(simulate(exe, h, a, p, s), PROGRAMS[n])))
    results = {r.name: r for r in sim.run_all(jobs)}
    lines = []
    for name, runs in RUNS.items():
        lines.append(f"{name}:")
        for label, tick, _, _ in runs:
            r = results[f"{name}/{label}"]
            lines.append(f"  {label:18} {tick:6} cycles in a tick: {'passed' if r.ok else 'FAILED'}, {r.number('cycles')} cycles, {r.number('records')} instructions, "
                         f"{r.number('interrupts')} interrupts, {r.number('traps')} exceptions")
        lines += ["  what it printed in the first run:", *(f"    {x}" for x in said(results[f"{name}/{runs[0][0]}"].text))]
    bad = sum(not r.ok for r in results.values())
    lines.append(f"{len(results)} runs, {bad} failed, {sum(r.number('records') for r in results.values())} instructions compared with Spike, "
                 f"{sum(r.number('interrupts') for r in results.values())} interrupts")
    print("\n".join(lines))
    if args.save and not bad:
        save("lockstep.txt", before, what, SOURCES, lines)
    return int(bad > 0)


def fpga_image(mhz):
    """The kernel test as a memory image of the FPGA system, for fpga.py."""
    import fpga
    return fpga.ram_image(compile_program("kernel_test", round(mhz * 1e6), 12288, board=True))


def on_fpga(args):
    import fpga
    what = f"The kernel test on the FPGA system at {fpga.FINAL_MHZ:g} MHz, in Verilator, with a tick of 1 ms; read from the serial line."
    before = head(what, SOURCES_FPGA)
    r = fpga.simulate(fpga.build_sim(fpga.FINAL_MHZ), fpga_image(fpga.FINAL_MHZ), "freertos", ["+timeout=100000000"])
    passed(r, PROGRAMS["kernel_test"])
    lines = [*said(r.text), f"{'passed' if r.ok else 'FAILED'}, {r.number('cycles')} cycles, {r.number('cycles') / fpga.FINAL_MHZ / 1e6:.3f} s at this clock"]
    print("\n".join(lines))
    if not r.ok:
        print(f"FAIL {r.note}\n     log: {r.log}")
    elif args.save:
        save("fpga.txt", before, what, SOURCES_FPGA, lines)
    return int(not r.ok)


# --- Faults ---------------------------------------------------------------------------------------
# In the software: name, file, what it says, what it says with the fault. Spike would run the same wrong program,
# so only the test itself can notice these.
SOFTWARE_FAULTS = [
    ("register_not_saved", "portContext.h", "    store_x x27, 25 * portWORD_SIZE( sp )\n", ""),
    ("register_not_restored", "portContext.h", "load_x x7,  5  * portWORD_SIZE( sp )\nload_x x8,", "load_x x8,"),
    ("nesting_not_restored", "portContext.h", "store_x t0, 0 ( t1 ) ", "nop "),
    ("mstatus_not_restored", "portContext.h", "csrw mstatus, t3", "nop"),
    ("ecall_returns_to_itself", "portASM.S", "addi a1, a1, 4 ", "addi a1, a1, 0 "),
    ("interrupt_skips_one", "portASM.S", "    store_x a1, 0( sp )                 /* Asynchronous", "    addi a1, a1, 4\n    store_x a1, 0( sp )                 /* Asynchronous"),
    ("tick_not_moved_on", "portASM.S", "        sw a2, 0(a0)  ", "        nop  "),
    ("compare_high_word", "portASM.S", "        sw a3, 4(a0)  ", "        nop  "),
    ("deadline_carry", "portASM.S", "add t2, a3, t1 ", "mv t2, a3 "),
    ("no_interrupt_stack", "portASM.S", "    load_x sp, xISRStackTop             /* Switch to ISR stack. */\n    j handle_interrupt", "    j handle_interrupt"),
    ("critical_section_open", "portmacro.h", '__asm volatile ( "csrc mstatus, 8" )', "do { } while( 0 )"),
    ("tick_lost", "portASM.S", "        call xTaskIncrementTick\n        beqz a0, processed_source", "        lw a0, uxTimerIncrementsForOneTick\n        beqz a0, processed_source"),
]
# In the hardware: faults of scripts/props.py in what FreeRTOS uses of traps, interrupts, CSRs and the timer, two in
# FENCE.I, which it does not use, and three more of the timer.
HARDWARE_FAULTS = {
    **{n: MUTANTS[n] for n in ("csr_no_hold", "csr_hold_short", "csr_new_value", "csr_clear", "trap_mpie", "mret_mie", "irq_mepc", "irq_cause_late",
                               "irq_executes", "irq_no_flush", "irq_priority", "irq_slow", "soft_lost", "trap_mtval", "timer_one_late",
                               "time_high_adds", "fence_i_plain", "flush_target")},
    "timer_equal_only": ("rvp_timer", "irq_timer_q <= (mtime_q >= mtimecmp_q);", "irq_timer_q <= (mtime_q == mtimecmp_q);"),
    "timer_low_word_only": ("rvp_timer", "irq_timer_q <= (mtime_q >= mtimecmp_q);", "irq_timer_q <= (mtime_q[15:0] >= mtimecmp_q[15:0]);"),
    "soft_never_cleared": ("rvp_timer", "msip_d = req_wdata_i[0];", "msip_d = 1'b1;"),
}


def hardware(name):
    """A simulator of the core with one fault. Every fault has directories of its own."""
    module, old, new = HARDWARE_FAULTS[name][:3]
    d = WORK / "faults" / name
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(REPO / "rtl", d / "rtl")
    f = d / "rtl" / f"{module}.sv"
    code = f.read_text(encoding="utf-8")
    if code.count(old) != 1:
        raise SystemExit(f"freertos.py: fault {name} does not fit {f.name} any more")
    f.write_text(code.replace(old, new), encoding="utf-8")
    r = subprocess.run(["bash", REPO / "scripts/sim.sh", "build", "full"], env={**os.environ, "RVP_RTL_DIR": str(d / "rtl"), "RVP_WORK": str(d)},
                       capture_output=True, text=True)
    exe = d / "sim/build/verilator_full/sim"
    if r.returncode or not exe.exists():
        raise SystemExit(f"freertos.py: building with the fault {name} failed\n{r.stdout}{r.stderr}")
    return exe


def how(r):
    """What went wrong, in the words of the program or of the test bench. The first value says whether the program
    noticed it: a message of its own, an error code (that of the start-up code is 0x700 + the cause of a trap), or no
    end at all."""
    m = re.search(r"^.*(?:FAILED|too short).*$", without_checker(r.text), re.M)
    if m:
        return True, m.group(0).strip()[:90]
    m = re.search(r"^TB program reported failure, code (\d+)", r.text, re.M)
    if m:
        return True, f"ends with the error code {int(m.group(1)):#x}"
    if re.search(r"^TB FAIL timeout", r.text, re.M):
        return True, "never ends"
    m = re.search(r"LOCKSTEP MISMATCH.*|irq_latency: .*|TB scoreboard: .*|TB (?:ERROR|FAIL).*", r.text)
    return False, re.sub(r" +", " ", m.group(0).strip())[:90] if m else r.note[:90]


def faults(args):
    what = ("The kernel test with one fault at a time, first on its own, then with the lockstep checker, the assertions and the "
            "test bench's check of the interrupt latency.")
    before = head(what, SOURCES_FAULTS)
    formal = (REPO / PROOFS).read_text(encoding="utf-8")
    if re.search(r"^# git tree of rtl/: (\w+)", formal, re.M).group(1) != provenance.rtl_tree():
        raise SystemExit(f"freertos.py: {PROOFS} does not belong to the RTL in rtl/")
    good = sim.build_sim("verilator", "full")
    hexfile = program("kernel_test", QUICK_HZ)
    # The same one-cycle memories as mode 0, but the latency is not checked in this mode.
    alone_plus = ["+mode=3", "+rdy=0", "+rsp=1", "+nolockstep", "+verilator+noassert"]
    clean = passed(simulate(good, hexfile, "no_fault", alone_plus), PROGRAMS["kernel_test"])
    if not clean.ok:
        raise SystemExit("freertos.py: the kernel test fails without a fault")
    limit = 3 * clean.number("cycles")

    def one(job):
        name, fault = job
        exe, image = (good, program("kernel_test", QUICK_HZ, fault)) if fault else (hardware(name), hexfile)
        alone = passed(simulate(exe, image, f"fault_{name}", alone_plus, timeout=limit), PROGRAMS["kernel_test"])
        by_program, text = how(alone) if not alone.ok else (False, "")
        if by_program:
            return name, fault, "program", text
        if not fault:                               # Spike would run the same wrong software
            spike = simulate(exe, image, f"fault_{name}_lockstep", ["+mode=0"], timeout=limit)
            if not spike.ok:
                return name, fault, "checkers", how(spike)[1]
        proof = re.search(rf"^ +{name} +\w+ +FAIL +(\S+) at step \d+$", formal, re.M)
        if proof:
            return name, fault, "properties", f"not noticed here, only by a formal property, {proof.group(1)}"
        return name, fault, None, "MISSED"
    jobs = [(f[0], f) for f in SOFTWARE_FAULTS] + [(n, None) for n in HARDWARE_FAULTS]
    with cf.ThreadPoolExecutor(max(1, sim.JOBS // 2)) as pool:
        found = list(pool.map(one, jobs))
    lines = [f"  {'software' if fault else 'hardware'}  {name:24} {f'noticed by the {by}: {text}' if by in ('program', 'checkers') else text}" for name, fault, by, text in found]
    count = {k: sum(by == k for _, _, by, _ in found) for k in ("program", "checkers", "properties", None)}
    lines.append(f"{len(found)} faults: {count['program']} noticed by the program alone, {count['checkers']} only by the checkers around it, "
                 f"{count['properties']} not here but by the formal properties, {count[None]} missed")
    print("\n".join(lines))
    if args.save and not count[None]:
        save("faults.txt", before, what, SOURCES_FAULTS, lines)
    return int(count[None] > 0)


def everything(args):
    return max(f(args) for f in (lockstep, on_fpga, faults))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = {"quick": quick, "lockstep": lockstep, "fpga": on_fpga, "faults": faults, "all": everything}
    ap.add_argument("what", choices=list(commands))
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    return commands[args.what](args)


if __name__ == "__main__":
    sys.exit(main())
