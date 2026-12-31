#!/usr/bin/env python3
"""The branch target buffer in numbers (docs/predictor.md sections 1, 4 and 9).

  predictor.py choice [--save]   models of several predictors on the instructions the core retires
  predictor.py cycles [--save]   the RTL with buffers of 4 to 64 entries
  predictor.py speed [--save]    cycles and clock together, from results/ alone

The first two run CoreMark, Dhrystone and six small programs, each compiled in two ways, on FULL with one-cycle memories and in
lockstep with Spike, and read the logs of retired instructions. CoreMark and Dhrystone are built a second time with
the linker's relaxation, which turns calls through a register (AUIPC and JALR) into JAL.

choice: a model adds up the cost table of docs/spec.md section 5.14. Without a predictor it has to give
exactly the cycles measured. For each candidate it says how many cycles would be left.

cycles: every gap between two commits is compared with the same table and with a model of the buffer
that follows docs/predictor.md section 2. A gap that they do not explain is a failure, so what the
buffer predicted is checked on every instruction.

speed: a program is done sooner only if the cycles saved are not lost again by a slower clock. The cycles come
from cycles.txt, the clock from the layouts (medians of layouts_14.5ns.txt and layouts_16ns.txt; signoff/ for the complete one) and
from the FPGA builds (the shortest period that one of them needs).

Results go to results/predictor/. Run through scripts/predictor.sh.
"""
import argparse
import collections
import concurrent.futures as cf
import re
import sys

import bench
import cpi
import provenance
import sim

WORK = sim.WORK.parent / "predictor"
SIZES = (4, 8, 16, 32, 64)
MASK = 0xffffffff
BRANCH, JAL, JALR = 0x63, 0x6f, 0x67
PROGRAMS = [(name, n) for name, n in (("coremark", 2), ("dhrystone", 500), *((s, 0) for s in bench.SMALL if s != "memcpy"))]
# What is in the table of the document: the two benchmarks one by one, then the mean of all
RUNS = [(name, n, key, False) for key in bench.FLAG_SETS for name, n in PROGRAMS] + \
       [(name, n, key, True) for key in bench.FLAG_SETS for name, n in PROGRAMS[:2]]


def label(run):
    name, _, key, relax = run
    return f"{name}_{key}" + ("_relax" if relax else "")


def load(path):
    """(cycle, pc, instruction, rd, next pc) of the whole run, and the places of the first and the last read of
    mcycle, between which the program measures itself, or of both ends. The rest is needed too: a predictor
    has learned something by then."""
    rows, marks = [], []
    with open(path) as f:
        for line in f:
            w = line.split()
            insn = int(w[2], 16)
            if cpi.is_mcycle_read(insn):
                marks.append(len(rows))
            rows.append((int(w[0]), int(w[1], 16), insn, int(w[4][1:]), int(w[6], 16)))
    return rows, *((marks[0], marks[-1]) if len(marks) > 1 else (0, len(rows) - 1))


class Buffer:
    """The entries of docs/predictor.md section 2. The keywords are the variants of section 1."""
    def __init__(self, n, tag=8, target=12, strong=True, stay=True, ways=1):
        self.n, self.tag, self.target, self.strong, self.stay = n, tag, target, strong, stay
        self.entry = [None] * n                       # [strong, tag, low target bits]; None is not valid
        self.block = 2 + target

    def look(self, seq):
        e = self.entry[(seq >> 2) % self.n]
        if e and e[1] == (seq >> 2) // self.n % (1 << self.tag):
            return (seq >> self.block << self.block | e[2] << 2) & MASK
        return None

    def learn(self, seq, guess, goes, to):
        """goes: a branch that is taken or a JAL"""
        i = (seq >> 2) % self.n
        e = self.entry[i]
        near = to >> self.block == seq >> self.block
        if goes and guess == to:
            e[0] = self.strong
        elif goes and near:
            if e and e[0] and self.stay:
                e[0] = False
            else:
                self.entry[i] = [False, (seq >> 2) // self.n % (1 << self.tag), (to >> 2) % (1 << self.target)]
        elif guess is not None:
            if e[0]:
                e[0] = False
            else:
                self.entry[i] = None


def after_wrong(kind):
    """Cycles lost behind an instruction that EX redirects. The right path is fetched while a multiply or divide is still in EX
    or a CSR instruction holds the next one in ID, so there it costs nothing."""
    return 0 if kind in ("multiply", "divide", "system") else 2


def goes_away(pc, insn, nxt):
    """A taken transfer. A jump can lead to the instruction behind it, and is one all the same."""
    return insn & 0x7f in (JAL, JALR) or nxt != (pc + 4) & MASK


def base_cost(prev, insn, loss):
    """Cycles beyond one that have nothing to do with where the program goes. A load whose value the next instruction needs holds it only
    if that one is already there, and not if IF had taken the load for a jump: then the hold is over before it comes."""
    k, why = cpi.kind(insn), []
    if prev:
        if prev[0] == "load" and prev[1] and prev[1] in cpi.reads(insn) and not loss:
            why.append("load-use")
        if prev[0] == "system":
            why.append("CSR")
    if k in ("multiply", "divide"):
        why.append(k)
    return k, sum(cpi.COST[x] for x in why)


# --- Candidates -----------------------------------------------------------------------------------
class Candidate:
    """buffer: a Buffer in IF, a right prediction costs nothing. In ID, one cycle lost unless the instruction waits there
    anyway: jal, back (backward branches), counters (that many of two bits). perfect: free transfers."""
    def __init__(self, bits, buffer=None, jal=False, back=False, counters=0, perfect=()):
        self.bits, self.jal, self.back, self.n, self.perfect = bits, jal, back, counters, perfect
        self.buffer = Buffer(**buffer) if buffer else None
        self.count = [1] * counters

    def loss(self, pc, insn, nxt, held):
        op, seq = insn & 0x7f, (pc + 4) & MASK
        taken = goes_away(pc, insn, nxt)
        if op in self.perfect:
            return 0
        guess = self.buffer.look(seq) if self.buffer else None
        if self.buffer:
            self.buffer.learn(seq, guess, taken and op in (BRANCH, JAL), nxt)
        if op == JALR:
            return 2
        if guess is not None:
            return 0 if guess == nxt and taken else after_wrong(cpi.kind(insn))
        early = op == JAL and self.jal or op == BRANCH and self.back and insn >> 31
        if op == BRANCH and self.n:
            i = (pc >> 2) % self.n
            early = self.count[i] >= 2
            self.count[i] = min(3, self.count[i] + 1) if taken else max(0, self.count[i] - 1)
        if early:
            return max(0, 1 - held) if taken else 2
        return 2 if taken else 0

    def cycles(self, rows, first, last):
        total, prev, loss, before, start = 0, None, 0, 0, 0
        for i, (_, pc, insn, rd, nxt) in enumerate(rows[:last + 1]):
            k, cost = base_cost(prev, insn, loss)
            own = cpi.COST[k] if k in ("multiply", "divide") else 0
            if prev:
                total += 1 + loss + cost
            if i == first:
                start = total
            loss = self.loss(pc, insn, nxt, cost - own + before)      # before: the one ahead sat in EX for so long
            before, prev = own, (k, rd)
        return total - start


CANDIDATES = [
    ("no predictor", dict(bits=0)),
    ("JAL redirected in ID", dict(bits=0, jal=True)),
    ("JAL and backward branches redirected in ID", dict(bits=0, jal=True, back=True)),
    ("256 counters of 2 bits, redirect in ID, JAL too", dict(bits=512, jal=True, counters=256)),
    ("buffer in IF, 16 entries, whole tags and targets", dict(bits=928, buffer=dict(n=16, tag=26, target=30))),
    ("  8 tag bits, 12 target bits (chosen)", dict(bits=352, buffer=dict(n=16))),
    ("  the same, 4 entries", dict(bits=88, buffer=dict(n=4))),
    ("  the same, 8 entries", dict(bits=176, buffer=dict(n=8))),
    ("  the same, 32 entries", dict(bits=704, buffer=dict(n=32))),
    ("  the same, 64 entries", dict(bits=1408, buffer=dict(n=64))),
    ("  16 entries, 6 tag bits", dict(bits=320, buffer=dict(n=16, tag=6))),
    ("  16 entries, 4 tag bits", dict(bits=288, buffer=dict(n=16, tag=4))),
    ("  16 entries, 10 target bits", dict(bits=320, buffer=dict(n=16, target=10))),
    ("  16 entries, without the strong bit", dict(bits=336, buffer=dict(n=16, strong=False))),
    ("  16 entries, a new branch replaces a strong one at once", dict(bits=352, buffer=dict(n=16, stay=False))),
    ("  16 entries, and JAL redirected in ID", dict(bits=352, buffer=dict(n=16), jal=True)),
    ("every branch and JAL predicted right", dict(bits=None, perfect=(BRANCH, JAL))),
    ("every transfer predicted right, returns too", dict(bits=None, perfect=(BRANCH, JAL, JALR))),
]


def one_choice(path):
    rows, first, last = load(path)
    return rows[last][0] - rows[first][0], [Candidate(**k).cycles(rows, first, last) for _, k in CANDIDATES]


# --- The RTL --------------------------------------------------------------------------------------
def one_measured(path, entries):
    """Cycles and instructions, the transfers by outcome, and the gaps nothing explains."""
    rows, first, last = load(path)
    buffer = Buffer(entries) if entries else None
    seen, odd, prev, loss, pair = collections.Counter(), collections.Counter(), None, 0, False
    waited = False
    for i, (cycle, pc, insn, rd, nxt) in enumerate(rows[:last + 1]):
        if i == first:
            seen.clear()
        k, cost = base_cost(prev, insn, loss)
        if prev:
            extra = cycle - prev[2] - 1 - cost - loss
            # Behind two predicted transfers in a row a cycle may be missing: there is one register for the address. Behind the
            # transfer that waited it is free again, so it is never missing twice in a row.
            waited = pair and extra == 1
            if waited:
                seen["pair"] += 1
            elif extra:
                odd[(prev[0], k, extra)] += 1
        op, seq = insn & 0x7f, (pc + 4) & MASK
        taken = goes_away(pc, insn, nxt)
        guess = buffer.look(seq) if buffer else None
        if buffer:
            buffer.learn(seq, guess, taken and op in (BRANCH, JAL), nxt)
        right = taken and guess == nxt and op != JALR
        loss = 0 if right or (not taken and guess is None) else after_wrong(k)
        if taken:
            seen["right" if right else "return or call" if op == JALR else "wrong"] += 1
        elif guess is not None:
            seen["not taken" if op == BRANCH else "no transfer"] += 1
        pair = right and prev is not None and prev[3] and not waited
        prev = (k, rd, cycle, right)
    return rows[last][0] - rows[first][0], last - first, seen, odd


def simulate(configs):
    """Runs every program on every configuration; returns {(run, config): log of retired instructions}."""
    WORK.mkdir(parents=True, exist_ok=True)
    exe = sim.build_sims([("verilator", c) for c in configs])
    jobs, logs, check = [], {}, {}
    for run in RUNS:
        name, n, key, relax = run
        hexfile = bench.compile_program(name, "full", bench.FLAG_SETS[key], n, relax)
        for c in configs:
            log = WORK / f"{label(run)}.{c}.log"
            logs[run, c], check[f"{label(run)}.{c}"] = log.with_suffix(".retire"), run
            jobs.append((f"{label(run)}.{c}", lambda h=hexfile, l=log, c=c, nm=name: bench.simulate(
                exe[("verilator", c)], h, l, ["+mode=0", f"+retire={l.with_suffix('.retire')}"], 1, bench.SHORT if nm == "coremark" else None)))
    for r in sim.run_all(jobs):
        name, n = check[r.name][:2]
        if not r.ok or name == "coremark" and not bench.coremark_ok(r.text) or name == "dhrystone" and not bench.dhrystone_ok(r.text, n):
            raise SystemExit(f"predictor.py: {r.name} failed")
    return logs


def mean(values):
    product = 1.0
    for v in values:
        product *= v
    return product ** (1 / len(values))


def columns(speed):
    """The two benchmarks one by one, the geometric mean of the 16 runs, and that of the four relaxed ones."""
    names = [label(r) for r in RUNS]
    return [speed[names.index(x)] for x in ("coremark_O2", "coremark_tuned", "dhrystone_O2", "dhrystone_tuned")] + \
           [mean(speed[:16]), mean(speed[16:]), min(speed)]


HEAD = f"{'':58s}{'bits':>5s}{'CoreMark':>17s}{'Dhrystone':>18s}{'mean':>9s}{'relaxed':>9s}{'lowest':>9s}\n" + \
       f"{'':58s}{'':5s}{'-O2':>9s}{'tuned':>9s}{'-O2':>9s}{'tuned':>9s}{'16 runs':>9s}{'4 runs':>9s}{'of 20':>9s}\n"


def choice(args, pool):
    logs = simulate(["full"])
    found = list(pool.map(one_choice, [logs[r, "full"] for r in RUNS]))
    bad = [label(r) for r, (measured, c) in zip(RUNS, found) if c[0] != measured]
    text = "cycles without a predictor / cycles with it, " + ("the first row is exact" if not bad else f"MODEL WRONG on {bad}") + "\n" + HEAD
    for i, (name, k) in enumerate(CANDIDATES):
        speed = [c[0] / c[i] for _, c in found]
        text += f"{name:58s}{'-' if k['bits'] is None else k['bits']:>5}" + "".join(f"{x:9.3f}" for x in columns(speed)) + "\n"
    return "choice.txt", text, len(bad)


def cycles(args, pool):
    configs = {0: "full", **{n: "btb" if n == 16 else f"btb{n}" for n in SIZES}}
    for n in SIZES:
        sim.CONFIGS.setdefault(configs[n], {**sim.CONFIGS["btb"], "BTB_ENTRIES": n})
    logs = simulate(list(configs.values()))
    work = [(r, n) for r in RUNS for n in configs]
    got = dict(zip(work, pool.map(one_measured, [logs[r, configs[n]] for r, n in work], [n for _, n in work])))
    odd = sum(sum(g[3].values()) for g in got.values())
    text = f"measured cycles without the buffer / with it; gaps between two commits that the rules do not explain: {odd}\n" + HEAD
    for n in SIZES:
        speed = [got[r, 0][0] / got[r, n][0] for r in RUNS]
        text += f"{f'{n} entries':58s}{n * 22:>5}" + "".join(f"{x:9.3f}" for x in columns(speed)) + "\n"
    text += f"\n16 entries, run by run. Taken transfers: predicted right, not (branch or JAL), through a register. Wrong guesses: a branch that is not\n" \
            f"taken, an instruction that is no transfer. pairs: cycles lost behind two predicted transfers in a row.\n" \
            f"{'run':24s}{'cycles':>9s}{'with it':>9s}{'faster':>8s}{'CPI':>7s}{'with it':>8s}{'right':>9s}{'not':>7s}{'JALR':>7s}{'not taken':>10s}{'other':>6s}{'pairs':>6s}\n"
    for r in RUNS:
        (c0, i0, *_), (c1, i1, seen, _) = got[r, 0], got[r, 16]
        text += f"{label(r):24s}{c0:9d}{c1:9d}{c0 / c1:8.3f}{c0 / i0:7.3f}{c1 / i1:8.3f}" + \
                f"{seen['right']:9d}{seen['wrong']:7d}{seen['return or call']:7d}{seen['not taken']:10d}{seen['no transfer']:6d}{seen['pair']:6d}\n"
    for (r, n), g in got.items():
        if g[3]:
            print(f"   {label(r)}, {n} entries: unexplained {g[3].most_common(4)}")
    return "cycles.txt", text, odd


def tree_of(text):
    """The git id of rtl/ that a results file names."""
    return re.search(r"(?:git tree of rtl/:|sources: rtl) (\w{12})", text)[1]


def speed():
    """From what is recorded already, so that every number of it can be looked up."""
    results = sim.REPO / "results"
    read = lambda name: (results / name).read_text(encoding="utf-8") if (results / name).exists() else ""
    cycle_text = read("predictor/cycles.txt")
    tree = tree_of(cycle_text)
    fewer = {int(m[1]): [float(x) for x in m[2].split()]                              # cycles without / with, as in HEAD
             for m in re.finditer(r"^(\d+) entries +\d+((?: +[\d.]+){7})$", cycle_text, re.M)}
    out = [f"{'':30s}{'period':>8s}{'clock':>8s}{'CoreMark':>17s}{'Dhrystone':>18s}{'mean':>9s}{'lowest':>9s}   CoreMark -O2 with the",
           f"{'':30s}{'ns':>8s}{'ratio':>8s}{'-O2':>8s}{'tuned':>9s}{'-O2':>9s}{'tuned':>9s}{'16 runs':>9s}{'of 20':>9s}   worst and best clocks"]
    missing = []

    def same_rtl(found, where):
        if found != tree:
            raise SystemExit(f"predictor.py: {where} belongs to rtl {found}, the cycles to {tree}")

    def row(text, period, none, gains, spread="", note=""):
        ratio = none / period
        g = [x * ratio for x in gains]
        out.append(f"{'  ' + text:30s}{period:8.2f}{ratio:8.3f}{g[0]:8.3f}" + "".join(f"{x:9.3f}" for x in (*g[1:5], g[6])) + (f"   {spread}" if spread else "") + (f"   {note}" if note else ""))

    out.append("cycles alone, the same clock")
    for n, g in fewer.items():
        out.append(f"{f'  {n} entries':46s}{g[0]:8.3f}" + "".join(f"{x:9.3f}" for x in (*g[1:5], g[6])))
    for asked in ("14.5", "16"):
        text = read(f"predictor/layouts_{asked}ns.txt")
        if not text:
            missing.append(f"layouts_{asked}ns.txt")
            continue
        table = text.split("period needed, the larger of the two")[1].split("\n\n")[0]
        found = {m[1]: (m[2], *(float(x) for x in m[3].split())) for m in re.finditer(r"^  (\w+) (\w{12})((?: +[\d.]+){3})", table, re.M)}
        capacitance = {m[1]: m[2] for m in re.finditer(r"^  (\w+) \w{12} +\d+ of (?=\d+ +\d+ \(\d+\) +(\d+) \(\d+\)$)", text, re.M)}
        members = len(re.search(r"\(variant at utilisation\): (.*)", text)[1].split(", "))
        out.append(f"sky130, medians of {members} layouts each, asked for {asked} ns")
        _, none, best_none, worst_none = found["none"]
        for name, (rtl, median, lowest, highest) in found.items():
            if name == "earlier":
                row("the RTL from before", median, none, [1] * 7)
                continue
            same_rtl(rtl, f"{name} in layouts_{asked}ns.txt")
            n = int(name.removeprefix("btb")) if name != "none" else 0
            bad = int(capacitance[name])
            row(f"{n} entries" if n else "no buffer", median, none, fewer.get(n, [1] * 7),
                f"{fewer[n][0] * best_none / highest:.3f} to {fewer[n][0] * worst_none / lowest:.3f}" if n else "",
                f"capacitance violations in {bad} of {members}" if bad else "")
    full = {n: read(f) for n, f in ((0, "full/final/summary.txt"), (16, "predictor/signoff/summary.txt"))}
    if all(re.search(r"^  CLEAN$", t, re.M) for t in full.values()):
        same_rtl(tree_of(full[16]), "signoff/summary.txt")
        clocks = {n: float(re.search(r"period ([\d.]+) ns, .*, full flow,", t)[1]) for n, t in full.items()}
        out.append("sky130, one complete layout each, no violations at the clock given, so the gain is that of the cycles")
        row(f"the reported one{'' if tree_of(full[0]) == tree else ' (RTL before)'}", clocks[0], clocks[0], [1] * 7)
        row("16 entries", clocks[16], clocks[0], fewer[16])
    else:
        missing.append("signoff/summary.txt")
    board, tried = "arty_a7_35", {}
    for n, f in (("before", f"fpga/{board}.txt"), *((n, f"predictor/{board}_btb{n}.txt") for n in (0, *SIZES))):
        text = read(f)
        if n == "before" and text and tree_of(text) == tree:
            continue
        if text:
            if n != "before":
                same_rtl(tree_of(text), f)
            tried[n] = {float(m[1]): (1000 / float(m[1]) - float(m[3]), m[2] == "met") for m in re.finditer(r"^ *([\d.]+) (met|MISSED) +(-?[\d.]+)", text, re.M)}
        elif n in (0, 16, 32):
            missing.append(f.split("/")[1])
    if 0 in tried:            # the clocks that every size was built at, for more tries find a better one
        common = sorted(set.intersection(*(set(b) for b in tried.values())))
        top = {n: max((mhz for mhz in common if b[mhz][1]), default=0) for n, b in tried.items()}
        out.append(f"Artix-7 (Arty A7-35T), the shortest period that one of {len(common)} builds needs, asked for {', '.join(f'{x:g}' for x in common)} MHz")
        for n, b in tried.items():
            g = fewer.get(n, [1] * 7)
            row("the RTL from before" if n == "before" else f"{n} entries" if n else "no buffer", min(b[mhz][0] for mhz in common), min(tried[0][mhz][0] for mhz in common), g,
                note=(f"meets {top[n]:g} MHz" + (f", and at the clocks met CoreMark -O2 is {g[0] * top[n] / top[0]:.3f}" if n and top[0] and n != "before" else "")) if top[n] else "meets none")
    for f in missing:
        print(f"   not there yet, left out: {f}")
    head = "programs per second with the buffer / without it: the ratio of the cycles times that of the clocks\n"
    return "speed.txt", head + "\n".join(out) + "\n", 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["choice", "cycles", "speed"])
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    tree = provenance.rtl_tree()
    if args.what == "speed":            # belongs to the RTL that the cycles were measured on
        name, text, bad = speed()
        tree = tree_of((sim.REPO / "results/predictor/cycles.txt").read_text(encoding="utf-8"))
    else:
        with cf.ProcessPoolExecutor(sim.JOBS) as pool:
            name, text, bad = {"choice": choice, "cycles": cycles}[args.what](args, pool)
    print(text, end="")
    if args.save and not bad:
        f = sim.REPO / "results/predictor" / name
        f.parent.mkdir(parents=True, exist_ok=True)
        clock = "" if args.what != "speed" else " The clock is from timing analysis of layouts and FPGA builds."
        f.write_text(f"# Written by scripts/predictor.py {args.what}. FULL (rvp_full_top) in Verilator with one-cycle memories; simulated.{clock}\n"
                     f"# git tree of rtl/: {tree}\n" + text, newline="\n")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
