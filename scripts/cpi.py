#!/usr/bin/env python3
"""Where the cycles of the benchmarks go (docs/spec.md section 5.14).

  cpi.py [--iterations N] [--runs N] [--save]

Runs CoreMark and Dhrystone on FULL with one-cycle memories, in lockstep with Spike, and reads the
log of retired instructions. Every gap between two commits inside the timed part is compared with
the cost table of the specification: 1 cycle for the instruction, 2 behind a taken transfer, 1 for a
load-use pair, 4 for a multiply, 34 for a divide, 3 behind a CSR instruction. A gap that the table
does not explain is counted and is a failure, so the table is checked on every instruction. The core has no branch target
buffer here; with one, scripts/predictor.py does the same.
"""
import argparse
import collections
import sys

import bench
import provenance
import sim

CLASS = {0x63: "branch", 0x6f: "jump", 0x67: "jump", 0x03: "load", 0x23: "store", 0x73: "system", 0x0f: "fence"}
COST = {"taken branch": 2, "jump": 2, "load-use": 1, "multiply": 4, "divide": 34, "CSR": 3}


def kind(insn):
    op = insn & 0x7f
    if op == 0x33 and insn >> 25 == 1:
        return "divide" if insn >> 14 & 1 else "multiply"
    return CLASS.get(op, "ALU")


def reads(insn):
    """The registers the instruction reads."""
    op, rs1, rs2 = insn & 0x7f, insn >> 15 & 31, insn >> 20 & 31
    if op in (0x33, 0x23, 0x63):
        return rs1, rs2
    if op in (0x13, 0x03, 0x67) or op == 0x73 and insn >> 12 & 7 in (1, 2, 3):
        return (rs1,)
    return ()


def is_mcycle_read(insn):
    return insn & 0xfffff07f == 0xb0002073


def analyse(path):
    """Counts between the first and the last read of mcycle, the two ends of the timed part."""
    with open(path) as f:
        marks = [i for i, line in enumerate(f) if is_mcycle_read(int(line.split()[2], 16))]
    first, last = marks[0], marks[-1]
    mix, lost, odd, prev = collections.Counter(), collections.Counter(), collections.Counter(), None
    with open(path) as f:
        for i, line in enumerate(f):
            if i < first:
                continue
            if i > last:
                break
            w = line.split()
            cycle, pc, insn, rd, nxt = int(w[0]), int(w[1], 16), int(w[2], 16), int(w[4][1:]), int(w[6], 16)
            k = kind(insn)
            if prev:
                p_cycle, p_kind, p_rd, p_taken = prev
                why = []
                if p_taken:
                    why.append("jump" if p_kind == "jump" else "taken branch")
                if p_kind == "load" and p_rd and p_rd in reads(insn):
                    why.append("load-use")
                if k in ("multiply", "divide"):
                    why.append(k)
                if p_kind == "system":
                    why.append("CSR")
                mix[k] += 1
                for x in why:
                    lost[x] += 1
                unexplained = cycle - p_cycle - 1 - sum(COST[x] for x in why)
                if unexplained:
                    odd[(p_kind, k, unexplained)] += 1
                cycles = cycle - start
            else:
                start = cycle
            prev = (cycle, k, rd, nxt != (pc + 4) & 0xffffffff)
    return cycles, sum(mix.values()), mix, lost, odd


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--iterations", type=int, default=2, help="of CoreMark")
    ap.add_argument("--runs", type=int, default=500, help="of Dhrystone")
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    exe = sim.build_sims([("verilator", "full")])[("verilator", "full")]
    jobs, meta = [], {}
    for key, flags in bench.FLAG_SETS.items():
        for name, n in (("coremark", args.iterations), ("dhrystone", args.runs)):
            log = bench.WORK / f"cpi_{name}_{key}.log"
            hexfile = bench.compile_program(name, "full", flags, n)
            meta[f"{name}/{key}"] = (name, n, flags, log.with_suffix(".retire"))
            jobs.append((f"{name}/{key}", lambda h=hexfile, l=log, nm=name: bench.simulate(
                exe, h, l, ["+mode=0", f"+retire={l.with_suffix('.retire')}"], 1, bench.SHORT if nm == "coremark" else None)))
    bad, out = 0, []
    for r in sim.run_all(jobs):
        name, n, flags, retire = meta[r.name]
        valid = bench.coremark_ok(r.text) if name == "coremark" else bench.dhrystone_ok(r.text, n)
        cycles, insns, mix, lost, odd = analyse(retire)
        retire.unlink()
        bad += not (r.ok and valid) or bool(odd)
        out += [f"{name}, {n} iterations, {flags}",
                f"  {cycles} cycles, {insns} instructions, CPI {cycles / insns:.3f}, run {'valid' if r.ok and valid else 'NOT VALID'}",
                "  mix: " + ", ".join(f"{k} {100 * v / insns:.1f} %" for k, v in mix.most_common())]
        for k, v in sorted(lost.items(), key=lambda x: -x[1] * COST[x[0]]):
            out.append(f"  {k:13s} {100 * v / insns:5.2f} % of instructions x {COST[k]:2d} = CPI {v * COST[k] / insns:.3f}, {100 * v * COST[k] / cycles:.1f} % of the cycles")
        out.append(f"  gaps that the cost table does not explain: {sum(odd.values())}" + (f" {odd.most_common(5)}" if odd else ""))
    text = "\n".join(out) + "\n"
    print(text, end="")
    if args.save:
        f = sim.REPO / "results/bench/cpi.txt"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("# Written by scripts/cpi.py. FULL (rvp_full_top) in Verilator with one-cycle memories; simulated.\n"
                     f"# git tree of rtl/: {provenance.rtl_tree()}\n" + text)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
