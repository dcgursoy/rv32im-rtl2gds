#!/usr/bin/env python3
"""The routed netlist of the FULL macro against the RTL: a formal proof (docs/spec.md section 9.1).

  equiv.py RUN [--faults N] [--save [DIR]]     RUN is a run of scripts/harden.py, variant 0

Both designs are cut at their registers. What is left is logic without memory: from the inputs and the
register contents to the outputs and the next register contents. ABC compares the two. Together with
equal reset values that is an induction over time: if the registers correspond once, they do so for
ever, and the outputs are the same. Nothing about the environment is assumed.

Registers correspond by name. Synthesis changed three things, which are written down below and are
part of what is proven:

  CONST    registers that can only hold 0 and are not in the netlist
  DUP      registers that always equal another one and were merged with it
  the state of the multiply/divide unit, three bits in the RTL and one flop per state in the netlist;
  the proof includes that the RTL never leaves the five codes

A register that cannot be matched, a cell without a function or a different reset value is an error. The
cells' functions come from the liberty file of the library, so this says nothing about the
transistors; LVS compares those with the netlist. Registers without a reset (the register file)
start with the same unknown contents on both sides.

--faults N changes N cells of the netlist, one at a time (a NAND into a NOR, an AND into an OR and so on), and
requires a counterexample for each. --save writes equivalence.txt to results/full/final or to the folder given.
Run through scripts/equiv.sh.
"""
import argparse
import json
import os
import pathlib
import random
import re
import subprocess
import sys
import time

import harden
import provenance

REPO = harden.REPO
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "equiv"
LIB = pathlib.Path(os.environ["PDK_ROOT"]) / "sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
TOP = "rvp_full_top"
CONST = ("u_core.idex_q[18]", "u_core.exmem_q[21]", "u_core.memwb_q[18]")    # bit 4 of the cause: no code above 15
DUP = {"u_core.idex_q[137]": "u_core.idex_q[135]"}                           # operand B is 4 exactly for JAL and JALR
STATE = "u_core.g_muldiv.u_muldiv.state_q"
CODES = (0, 4, 2, 1, 3)      # RTL code of flop 0 to 4 of the netlist, from the FSM_RECODE step of the synthesis log
# One net, two names: the one Yosys keeps for the RTL and the one in the netlist.
ALIAS = {"u_core.u_csr.mcountinhibit[0]": "u_core.u_csr.stop_cy_q", "u_core.u_csr.mcountinhibit[2]": "u_core.u_csr.stop_ir_q",
         "u_core.ex_size[1]": "u_core.g_muldiv.u_muldiv.want_rem", "u_core.ex_size[0]": "u_core.idex_q[131]"}
SWAP = {"nand2": "nor2", "nor2": "nand2", "and2": "or2", "or2": "and2", "nand3": "nor3", "nor3": "nand3",
        "a21oi": "o21ai", "o21ai": "a21oi", "a21o": "o21a", "o21a": "a21o"}


def tool(cmd, log):
    r = subprocess.run(cmd, cwd=WORK, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    (WORK / log).write_text(r.stdout + r.stderr)
    return r


def cut(side, read):
    """Reads one design and writes SIDE.blif, in which every register is a set of ports: NAME/q is an
    input; NAME/d, NAME/c and NAME/r are outputs. Returns {register: reset value or none}."""
    # Only registers keep their names, so that nothing else can be taken for a common point.
    script = f"""{read}
opt_expr
clean
techmap
splitnets -ports
opt_clean -purge
select -set q t:$_DFF_* %co1:+[Q] w:* %i
rename -hide w:* @q %d
rename {TOP} {side}
select -assert-none t:$_DLATCH* t:$_SR* t:$_ALDFF* t:$_DFFSR* t:$_DFFE* t:$_SDFF*
""" + "".join(f"select -write {side}.{n} {side}/t:$_DFF_{c} %co1:+[Q] {side}/w:* %i\n" for n, c in
              (("n0", "PN0_"), ("p0", "PP0_"), ("n1", "PN1_"), ("p1", "PP1_"), ("none", "P_"))) + f"""
expose -evert-dff -sep / {side}
techmap
opt_expr
opt_clean -purge
write_blif -top {side} {side}.blif
"""
    (WORK / f"{side}.ys").write_text(script)
    r = tool(["yosys", "-q", f"{side}.ys"], f"{side}.log")
    if r.returncode:
        raise SystemExit(f"equiv.py: Yosys failed on {side}, see {WORK / side}.log\n{(r.stdout + r.stderr)[-500:]}")
    return {x.split("/", 1)[1].strip(): n[-1] if n != "none" else "none"
            for n in ("n0", "p0", "n1", "p1", "none") for x in (WORK / f"{side}.{n}").read_text().splitlines()}


def ports(side):
    text = (WORK / f"{side}.blif").read_text().replace("\\\n", " ")
    return [re.search(rf"^\.{k} (.*)$", text, re.M).group(1).split() for k in ("inputs", "outputs")]


def esc(name):
    return f"\\{name} "


def wrap(side):
    """A frame around SIDE.blif that applies the correspondence, so that both frames have the same ports."""
    ins, outs = ports(side)
    rtl = side == "rtl"
    pins, given, results, code = [], set(), set(), []

    def onehot(s):
        return "{" + ", ".join(f"{s} == 3'd{c}" for c in reversed(CODES)) + "}"

    for n in ins:
        reg, _, part = n.partition("/")
        if part and reg.startswith(STATE):
            pins.append(f".{esc(n)}(state[{reg[len(STATE) + 1:-1]}])")
        elif part and rtl and reg in CONST:
            pins.append(f".{esc(n)}(1'b0)")
        else:
            name = {**ALIAS, **DUP}.get(reg, reg) if rtl and part else reg
            given.add(name + ("/q" if part else ""))
            pins.append(f".{esc(n)}({esc(name + ('/q' if part else ''))})")
    for n in outs:
        reg, _, part = n.partition("/")
        if part == "v":
            continue        # expose gives 0 for every reset value; they are compared from the flop types
        if part and reg.startswith(STATE):
            pins.append(f".{esc(n)}(state_{part}[{reg[len(STATE) + 1:-1]}])")
            continue
        name = ALIAS.get(reg, reg) if rtl and part else reg
        if rtl and part and (reg in CONST or reg in DUP):
            if part != "d":
                continue
            name, part = f"removed {reg}".replace(" ", "_"), "d"
        full = name + (f"/{part}" if part else "")
        results.add(full)
        pins.append(f".{esc(n)}({esc(full)})")
    if not rtl:
        for reg in CONST:
            code.append(f"assign {esc(f'removed_{reg}/d')} = 1'b0;")
        for reg, other in DUP.items():
            code.append(f"assign {esc(f'removed_{reg}/d')} = {esc(other + '/d')};")
        results |= {f"removed_{reg}/d" for reg in (*CONST, *DUP)}
    bits = 3 if rtl else 5
    code += ["wire [2:0] s = (code > 3'd4) ? 3'd0 : code;", f"wire [{bits - 1}:0] state = {'s' if rtl else onehot('s')};",
             *(f"wire [{bits - 1}:0] state_{p};" for p in "dcr"),
             f"assign next = {onehot('state_d') if rtl else 'state_d'};", f"assign legal = {'state_d <= 3' + chr(39) + 'd4' if rtl else 1};",
             "assign same = {&state_c, |state_c, &state_r, |state_r};"]
    given, results = sorted(given), sorted(results)
    (WORK / f"{side}_frame.v").write_text(
        f"module frame({', '.join(['code', *map(esc, given), 'next', 'legal', 'same', *map(esc, results)])});\n"
        "input [2:0] code; output [4:0] next; output legal; output [3:0] same;\n"
        + "".join(f"input {esc(x)};\n" for x in given) + "".join(f"output {esc(x)};\n" for x in results)
        + "\n".join(code) + f"\n{side} u ({', '.join(pins)});\nendmodule\n")
    (WORK / f"{side}_frame.ys").write_text(f"read_blif {side}.blif\nread_verilog {side}_frame.v\nhierarchy -check -top frame\nproc\nflatten\n"
                                           f"techmap\nopt_expr\nopt_clean -purge\nwrite_blif -top frame {side}_frame.blif\n")
    r = tool(["yosys", "-q", f"{side}_frame.ys"], f"{side}_frame.log")
    if r.returncode:
        raise SystemExit(f"equiv.py: Yosys failed, see {WORK / side}_frame.log\n{(r.stdout + r.stderr)[-500:]}")
    return given, results


def resets(rtl, gate):
    """Reset values of both sides under the correspondence; returns the registers that differ."""
    want = {ALIAS.get(n, n): v for n, v in rtl.items() if n not in CONST and n not in DUP and not n.startswith(STATE)}
    code = sum(1 << i for i in range(3) if rtl[f"{STATE}[{i}]"] == "1")
    want.update({f"{STATE}[{i}]": str(int(c == code)) for i, c in enumerate(CODES)})
    bad = [n for n in CONST if rtl.get(n) != "0"] + [a for a, b in DUP.items() if rtl.get(a) != rtl.get(b)]
    return bad + sorted(n for n in want.keys() | gate.keys() if want.get(n) != gate.get(n))


def compare(gate_text):
    """(equal?, what ABC says) for one netlist; rtl_frame.blif and its ports are there already."""
    (WORK / "gate.v").write_text(gate_text)
    kinds = "".join(f" {TOP}/t:sky130_*{k}*" for k in ("fill", "tap", "decap", "diode"))
    hide = " ".join(["w:*.[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*", "w:_[0123456789]*_", "w:net[0123456789]*", "w:clknet*"])
    flops = cut("gate", f"read_liberty -ignore_miss_func {LIB}\nread_verilog gate.v\ndelete{kinds}\nhierarchy -check -top {TOP}\nproc\nflatten\nrename -hide {hide}")
    return flops, wrap("gate")


def abc():
    r = tool(["yosys-abc", "-c", "cec -T 3000 rtl_frame.blif gate_frame.blif"], "abc.log")
    if "Networks are equivalent" in r.stdout:
        return True, "equivalent"
    found = re.search(r"at least (\d+) outputs: +(\S+)", r.stdout)
    if "NOT EQUIVALENT" in r.stdout and found:
        return False, f"different, for example {found.group(2)}"
    raise SystemExit(f"equiv.py: no verdict from ABC, see {WORK / 'abc.log'}\n{r.stdout[-500:]}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run")
    ap.add_argument("--faults", type=int, default=0)
    ap.add_argument("--save", nargs="?", const=REPO / "results/full/final", metavar="DIR")
    args = ap.parse_args()
    d = harden.WORK / args.run
    info = json.loads((d / "info.json").read_text())
    if info["variant"]:
        raise SystemExit("equiv.py: the instances of a variant have other names than in the RTL")
    if args.save and info["rtl_tree"] != provenance.rtl_tree():
        raise SystemExit(f"equiv.py: the run belongs to rtl {info['rtl_tree']}, not to the RTL in rtl/")
    WORK.mkdir(parents=True, exist_ok=True)
    start = time.time()
    files = " ".join(str(d / "rtl" / f"{s}.sv") for s in harden.SOURCES if (d / "rtl" / f"{s}.sv").exists())      # older runs have no rvp_btb
    params = "".join(f"chparam -set BTB_ENTRIES {n} {TOP}\n" for n in [info.get("btb", 0)] if n)
    rtl = cut("rtl", f"read_verilog -sv {files}\n{params}hierarchy -check -top {TOP}\nproc\nflatten\nmemory_map")
    frame = wrap("rtl")
    netlist = harden.netlist_file(d).read_text()
    gate, gate_frame = compare(netlist)
    if frame != gate_frame:
        odd = sorted(set(frame[0]) ^ set(gate_frame[0]) | set(frame[1]) ^ set(gate_frame[1]))
        raise SystemExit(f"equiv.py: {len(odd)} ports without a partner, for example {', '.join(odd[:8])}")
    different = resets(rtl, gate)
    if different:
        raise SystemExit(f"equiv.py: reset values differ: {', '.join(different[:8])}")
    equal, verdict = abc()
    lines = [f"{len(rtl)} registers in the RTL, {len(gate)} flops in the netlist: {len(CONST)} constant, {len(DUP)} duplicate, 2 more for the state of the multiply/divide unit",
             f"reset values: the same ({sum(v == 'none' for v in gate.values())} flops without a reset on both sides)",
             f"{len(frame[0]) + 3} inputs and register bits, {len(frame[1]) + 10} outputs, next values, clocks and resets compared: {verdict}"]
    print("\n".join(lines) + f"  [{time.time() - start:.0f} s]", flush=True)
    missed = 0
    if args.faults and equal:
        cells = [m for m in re.finditer(r"^( sky130_fd_sc_hd__)(\w+)(_\d+ )(\S+) ", netlist, re.M) if m.group(2) in SWAP]
        for m in random.Random(1).sample(cells, args.faults):
            size = "_1 "    # exists for every cell of the list
            _, other = compare(netlist[:m.start()] + m.group(1) + SWAP[m.group(2)] + size + m.group(4) + " " + netlist[m.end():])
            same, verdict = abc() if other == frame else (False, "ports differ")
            missed += same
            lines.append(f"  fault: {m.group(4)} {m.group(2)} -> {SWAP[m.group(2)]}: {'NOT FOUND' if same else verdict}")
            print(lines[-1], flush=True)
        lines.append(f"{args.faults} faults in the netlist, {args.faults - missed} found")
        print(lines[-1])
    if args.save and equal:
        out = pathlib.Path(args.save) / "equivalence.txt"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text("# Written by scripts/equiv.py: the routed netlist against the RTL, cut at the registers, by ABC.\n"
                       f"# Induction with k = 1, no assumption on the environment. git tree of rtl/: {info['rtl_tree']}, netlist {harden.netlist_hash(d)}\n"
                       + "\n".join(lines) + "\n")
    return 0 if equal and not missed else 1


if __name__ == "__main__":
    sys.exit(main())
