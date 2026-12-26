#!/usr/bin/env python3
"""RISC-V architecture tests (ACT4) on rvp_full_top.

  act4.py full   every test the framework selects for sw/act4/full: I, M, Zmmul, Zicsr, Zifencei
                 and the machine-mode groups Sm, Exceptions_Sm and Interrupts_Sm
  act4.py tiny   group E, on both TINY configurations

FULL uses the framework's own build. The checkout does not contain the privileged tests; the
framework's generator writes them first. The configuration database has no RV32E, so for TINY this
script carries out the framework's build steps for each group E test itself
(gen_compile_tasks in framework/src/act/build_plan.py at the pinned commit):

  1. compile with -DSIGNATURE                  test.sig.elf
  2. run on Sail, which writes the signature   test.sig
  3. turn it into assembler data               test.results
  4. compile with -DRVTEST_SELFCHECK           test.elf, which compares as it runs

Every program then runs in the project's testbench in two memory modes, in lockstep with
Spike. A pass needs both: the program's own comparison with Sail (it writes 1 to tohost and
prints RVCP-SUMMARY with PASSED) and no difference from Spike. Run it through scripts/act4.sh.
"""
import argparse
import concurrent.futures as cf
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

import sim

ACT = pathlib.Path(os.environ["RVP_SRC"]) / "riscv-arch-test"
OUT = pathlib.Path(os.environ["RVP_WORK"]) / "act4"
CONFIG = sim.REPO / "sw/act4/full"
UNPRIVILEGED = ["I", "M", "Zmmul", "Zicsr", "Zifencei"]     # what docs/spec.md section 3 claims
PRIVILEGED = "Sm,Exceptions,Interrupts"                     # the generator's names of the suites
# These write values for which Spike differs from this core by design (reconciliation table of
# docs/spec.md section 8.1). They run without Spike; the comparison with Sail is the test.
ALONE = {"Sm_mcsr_access-00": "mtvec mode bits", "Sm_mcsr_walk-01": "mtvec mode bits",
         "Sm_mcsr_walk-10": "mcountinhibit", "Sm_mcsr_cntr-00": "mcountinhibit", "Sm_misa-00": "misa writes"}
MODES = (("zero", ["+mode=0"], 1), ("random", ["+mode=1"], 7))


def sail_config(rv32e, ext_m, csrs, ram_base):
    """Sail's default configuration reduced to this core as docs/spec.md section 3 describes it.
    Without csrs it describes what the group E tests need: no CSR they could depend on."""
    text = subprocess.run(["sail_riscv_sim", "--print-default-config"], capture_output=True, text=True, check=True).stdout
    text = re.sub(r"^\s*//.*$", "", text, flags=re.M)
    c = json.loads(re.sub(r",(\s*[}\]])", r"\1", text))
    b = c["base"]
    b["xlen"], b["E"] = 32, rv32e
    b["misa"]["implemented"] = csrs
    b["privileged_isa_version"] = "Privileged_ISA_1_13" if csrs else "Privileged_ISA_1_11"
    b["hpmevent_width_bits"] = 32
    b["mcountinhibit"] = {"supported": csrs, "writable_bits": {"len": 32, "value": "0x5" if csrs else "0x0"}}
    b["mtvec"]["vectored"]["supported"] = not csrs
    b["mstatus"].update(fs_legal_states="ExtContext_Off", vs_legal_states="ExtContext_Off")
    for name in ("scounteren_writable_bits", "mcounteren_writable_bits", "hcounteren_writable_bits", "writable_hpm_counters"):
        b[name]["value"] = "0x0"
    b["medeleg"]["delegatable_bits"]["value"] = b["mideleg"]["delegatable_bits"]["value"] = "0x0"
    for name in ("stvec", "vstvec"):
        b[name]["direct"]["supported"] = b[name]["vectored"]["supported"] = False
    b["xtval_nonzero"] = {k: csrs for k in b["xtval_nonzero"]}
    b["xtval_nonzero"]["reserved_exceptions"] = False

    def off(node):                    # every extension off, whatever it is
        if isinstance(node, dict):
            for k, v in node.items():
                if k in ("supported", "mutable_misa") and isinstance(v, bool):
                    node[k] = False
                elif v == "CSRBit_Writable":
                    node[k] = "CSRBit_ReadOnlyZero"
                else:
                    off(v)
    ext = c["extensions"]
    off(ext)
    ext["V"].update(support_level="Disabled", vlen_exp=7, max_index_eew_exp=5)
    ext["Sdtrig"].update(num_triggers=0, triggers=[], breakpoint_reentrancy="No_reentrancy_support")
    ext["H"]["geilen"] = 31
    for name in ("hgatp_modes", "vsatp_modes"):
        ext["H"][name] = {k: k.startswith("Sv32") for k in ext["H"][name]}
    ext["Zifencei"]["supported"] = True
    ext["Zicsr"]["supported"] = csrs
    ext["M"]["supported"] = ext["Zmmul"]["supported"] = ext_m

    m = c["memory"]
    m["physaddr_bits"] = 32
    m["pmp"].update(count=0, usable_count=0)
    m["misaligned"]["exceptions"]["load_store"] = {"Some": "AlignmentException"}
    ram = next(r for r in m["regions"] if r["attributes"]["mem_type"] == "MainMemory")
    dev = next(r for r in m["regions"] if r["attributes"]["mem_type"] == "IOMemory" and r["attributes"]["writable"])
    ram["base"]["value"], ram["size"]["value"] = f"{ram_base:#x}", "0x400000"
    ram["attributes"]["atomic_support"], ram["attributes"]["reservability"] = "AMONone", "RsrvNone"
    ram["attributes"]["misaligned_exceptions"]["load_store"] = {"Some": "AlignmentException"}
    dev["base"]["value"], dev["size"]["value"] = "0x2000000", "0xe000000"
    m["regions"] = sorted([ram, dev], key=lambda r: int(r["base"]["value"], 16))
    c["platform"]["event_selectors"] = []
    c["platform"]["impid"] = 1 if csrs else 0
    return c


def sh(cmd, log, **kw):
    log.parent.mkdir(parents=True, exist_ok=True)
    return sim.sh(cmd, log, **kw)


def build_full(jobs):
    """The framework's generator for the privileged tests, then its build; returns the ELF files."""
    work, cfg, tests = OUT / "full", OUT / "full/config", OUT / "full/tests"
    shutil.rmtree(work, ignore_errors=True)
    shutil.copytree(CONFIG, cfg)
    (cfg / "sail.json").write_text(json.dumps(sail_config(False, True, True, 0x80000000), indent=1))
    cmd = ["uv", "run", "--frozen", "testgen", "testplans", "-o", tests, "--jobs", str(jobs), "--extensions", PRIVILEGED]
    if not sh(cmd, work / "testgen.log", cwd=ACT):
        raise SystemExit(f"act4.py: the framework's generator failed, see {work}/testgen.log")
    (tests / "rv32i").mkdir(exist_ok=True)
    for name in UNPRIVILEGED:                 # from the pinned checkout, which contains them
        shutil.copytree(ACT / "tests/rv32i" / name, tests / "rv32i" / name)
    shutil.copytree(ACT / "tests/env", tests / "env")
    cmd = ["uv", "run", "--frozen", "act", cfg / "test_config.yaml", "--test-dir", tests, "--workdir", work / "act", "--jobs", str(jobs)]
    if not sh(cmd, work / "build.log", cwd=ACT):
        raise SystemExit(f"act4.py: the framework's build failed, see {work}/build.log")
    return sorted((work / "act").glob("*/elfs/**/*.elf"))


def build_e(src, work, env):
    """The framework's four steps for one group E test; returns the ELF file or None."""
    d = work / src.stem
    d.mkdir(parents=True, exist_ok=True)
    march = re.search(r"^# MARCH: (\S+)", src.read_text(), re.M).group(1)
    base = [sim.PREFIX + "gcc", f"-I{work}/config", f"-T{work}/config/link.ld", "-Wl,--defsym=RAM_ORIGIN=0",
            "-O0", "-g", "-mcmodel=medany", "-nostdlib", f"-I{ACT}/tests/env", f"-I{env}", "-Wl,--defsym=__stack_size=128",
            "-Wl,--no-warn-rwx-segments", "-march=rv32e", "-Xassembler", f"-march={march}", "-mabi=ilp32e",
            "-DTEST_FLEN=0", f'-DTEST_FILE="{src.name}"']
    sig, results = d / "test.sig", d / "test.results"
    sail = json.loads((work / "config/sail.json").read_text())["platform"]
    defines = ["-DSIGNATURE", f"-DSAIL_CLINT_BASE_ADDRESS={sail['clint']['base']:#x}", f"-DSAIL_HARTID={sail['hartid']}",
               f"-DSAIL_SIMPLE_INTERRUPT_GENERATOR_BASE_ADDRESS={sail['simple_interrupt_generator']['base']:#x}"]
    if not sh([*base, *defines, src, "-o", d / "test.sig.elf"], d / "1.log"):
        return None
    if not sh(["sail_riscv_sim", "--config", work / "config/sail.json", f"--test-signature={sig}",
               "--signature-granularity", "4", d / "test.sig.elf"], d / "2.log"):
        return None
    process_signature_file(sig, 32)
    elf = d / f"{src.stem}.elf"
    if not sh([*base, "-DRVTEST_SELFCHECK", f'-DSIGNATURE_FILE="{results}"', "-DXLEN=32", src, "-o", elf], d / "4.log"):
        return None
    return elf


def comparison_can_fail(work):
    """Checks the checker: with one word of Sail's signature changed, the same program has to
    end as a failure in the comparison it carries out itself, and not for another reason."""
    d = work / "E-add-00"
    lines = (d / "test.results").read_text().splitlines()
    i = next(n for n, l in enumerate(lines) if n > 20 and re.fullmatch(r"\.word 0x[0-9a-f]{8}", l))
    lines[i] = f".word 0x{int(lines[i].split()[1], 16) ^ 0x10:08x}"
    (d / "changed.results").write_text("\n".join(lines) + "\n")
    log = (d / "4.log").read_text().splitlines()[0][2:].replace("test.results", "changed.results").replace("E-add-00.elf", "changed.elf")
    if not sh(["bash", "-c", log], d / "5.log"):
        return False
    r = sim.run("verilator", sim.build_sim("verilator", "tiny2"), sim.elf_to_hex(d / "changed.elf"), d / "changed-run.log",
                ["+mode=0", "+timeout=3000000"])
    return not r.ok and "RVCP-SUMMARY" in r.text and "FAILED" in r.text and "MISMATCH" not in r.text


def run_elfs(suite, elfs, configs, not_built=()):
    sims = sim.build_sims([("verilator", c) for c in configs])
    for name in not_built:
        print(f"FAIL {name}: did not build")

    def one(elf, config, mode, plus, seed):
        log = OUT / "run" / config / f"{elf.stem}-{mode}.log"
        plus = plus + ["+timeout=3000000"] + (["+nolockstep"] if elf.stem in ALONE else [])
        r = sim.run("verilator", sims[("verilator", config)], elf.with_suffix(".hex"), log, plus, seed)
        if r.ok and not re.search(r"RVCP-SUMMARY.*PASS", r.text):
            r.ok, r.note = False, "no RVCP-SUMMARY line with a pass"
        return r

    with cf.ThreadPoolExecutor(sim.JOBS) as pool:
        list(pool.map(sim.elf_to_hex, elfs))
    jobs = [(f"{c}/{e.stem}/{m}", lambda a=(e, c, m, p, s): one(*a)) for e in elfs for c in configs for m, p, s in MODES]
    code = sim.summary(suite, sim.run_all(jobs), len(not_built))
    groups = {}
    for e in elfs:
        groups.setdefault(e.stem.rsplit("-", 2)[0], []).append(e)
    print(f"{suite}: {len(elfs)} tests: " + ", ".join(f"{k} {len(v)}" for k, v in sorted(groups.items())))
    alone = [f"{e.stem} ({ALONE[e.stem]})" for e in elfs if e.stem in ALONE]
    if alone:
        print(f"{suite}: without Spike: " + ", ".join(alone))
    return code if elfs else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["full", "tiny"])
    args = ap.parse_args()
    if args.what == "full":
        return run_elfs("act4_full", build_full(sim.JOBS), ["full"])

    work = OUT / "tiny"
    shutil.rmtree(work, ignore_errors=True)
    (work / "config").mkdir(parents=True)
    shutil.copy(CONFIG / "link.ld", work / "config")
    (work / "config/sail.json").write_text(json.dumps(sail_config(True, False, False, 0), indent=1))
    env = work / "env"
    shutil.copytree(sim.REPO / "sw/act4/tiny", env)
    tests = sorted((ACT / "tests/rv32e/E").glob("*.S"))
    with cf.ThreadPoolExecutor(sim.JOBS) as pool:
        elfs = list(pool.map(lambda s: build_e(s, work, env), tests))
    code = run_elfs("act4_tiny", [e for e in elfs if e], ["tiny1", "tiny2"], [t.stem for t, e in zip(tests, elfs) if not e])
    seen = comparison_can_fail(work)
    print("act4_tiny: a changed signature word is " + ("reported as a failure" if seen else "NOT REPORTED"))
    return code if seen else 1


sys.path.insert(0, str(ACT / "framework/src"))
from act.sig_modify import process_signature_file  # noqa: E402  (needs only the standard library)

if __name__ == "__main__":
    sys.exit(main())
