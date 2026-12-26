#!/usr/bin/env python3
"""The slowest path between every two groups of registers and ports, from a finished run of harden.py.

  path_groups.py NAME... [--corner max_ss_100C_1v60] [--rows N]

The flow's setup report holds the worst path to every endpoint. This script sorts these by where they start and
end, and prints for each pair the smallest slack, the time from the start point's clock pin to the end point, and
the number of cells on the way (buffers and inverters apart). With several names, one block each.
"""
import argparse
import os
import pathlib
import re

WORK = pathlib.Path(os.environ["RVP_WORK"]) / "full"
GROUPS = [
    ("multiply/divide state", r"u_muldiv\."), ("register file", r"u_regfile\."), ("CSRs", r"u_csr\."), ("timer", r"u_timer\.|tmr_"),
    ("fetch state", r"u_fetch\."), ("ID/EX", r"idex_|fwd[12]_"), ("EX/MEM", r"exmem_"), ("MEM/WB", r"memwb_"),
    ("imem request pins", r"^imem_req_"), ("dmem request pins", r"^dmem_req_(?!ready)"), ("imem response pins", r"^imem_"),
    ("dmem response and ready pins", r"^dmem_"), ("interrupt pins", r"^irq"),
]
OUTPUTS = ("X", "Y", "Q", "Q_N", "COUT", "SUM")
BUFFER = re.compile(r"(clk)?(buf|inv)|dly|bufinv|clkdlybuf")


def group(net):
    return next((g for g, p in GROUPS if re.search(p, net)), "control")


def read(path):
    """[(slack, start net, end net, delay, cells, buffers)] of a report_checks file."""
    found = []
    for part in re.split(r"(?m)^Startpoint: ", path.read_text())[1:]:
        slack = re.search(r"(-?[\d.]+)\s+slack", part)
        start, end = part.split(None, 1)[0], re.search(r"^Endpoint: (\S+)", part, re.M).group(1)
        body = part.split("data arrival time")[0]
        if slack is None or "asynchronous" in body or re.search(r"^Path Group: async", part, re.M):
            continue
        pins = re.findall(r"^\s*(?:\d+\s+)?(?:[\d.]+\s+)?[\d.]+\s+-?[\d.]+\s+([\d.]+) [v^] (\S+)/(\w+) \(sky130_fd_sc_hd__(\w+)\)\n\s+(\S+) \(net\)", body, re.M)
        first = next((float(t) for t, i, p in re.findall(r"([\d.]+) [v^] (\S+)/(\w+) \(", body) if i == start and p == "CLK"), None)
        nets = [(float(t), i, cell, net) for t, i, p, cell, net in pins if p in OUTPUTS]
        if first is None:                       # starts at an input pin
            begin = re.search(r"([\d.]+) [v^] " + re.escape(start) + r" \(in\)", body)
            first, name = float(begin.group(1)), start
        else:
            nets = nets[next(k for k, n in enumerate(nets) if n[1] == start):]
            name = nets[0][3]
            nets = nets[1:]
        buffers = sum(BUFFER.match(n[2]) is not None for n in nets)
        found.append((float(slack.group(1)), name, end, first, float(re.findall(r"([\d.]+)\s*$", body)[-1]) - first, len(nets) - buffers, buffers))
    return found


def q_nets(run):
    """{flop instance: net on its output} of the final netlist."""
    text = next(iter(sorted((run / "final/nl").glob("*.v")) or sorted(run.glob("*/*.nl.v"), key=lambda p: int(p.parent.name.split("-")[0]), reverse=True))).read_text()
    return {i: net for i, net in re.findall(r"^\s*sky130_fd_sc_hd__(?:df|ed)\w+ (\S+) \(.*?\.Q\(\s*\\?(\S+?)\s*\)", text, re.M | re.S)}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("names", nargs="+")
    ap.add_argument("--corner", default="max_ss_100C_1v60")
    ap.add_argument("--rows", type=int, default=16)
    args = ap.parse_args()
    for name in args.names:
        run = WORK / name / "runs/run"
        sta = max(run.glob("*-openroad-stapostpnr"), key=lambda p: int(p.name.split("-")[0]))
        q, worst = q_nets(run), {}
        for slack, start, end, _, delay, cells, buffers in read(sta / args.corner / "max.rpt"):
            end = q.get(end, end)
            key = (group(start), group(end))
            if key not in worst or slack < worst[key][0]:
                worst[key] = (slack, delay, cells, buffers, start, end)
        print(f"{name}, {args.corner}: slowest path of each pair of groups")
        print(f"  {'slack':>7s} {'delay':>6s} {'cells':>5s} {'buf':>4s}  path")
        for (a, b), (slack, delay, cells, buffers, start, end) in sorted(worst.items(), key=lambda t: t[1][0])[:args.rows]:
            print(f"  {slack:7.3f} {delay:6.2f} {cells:5d} {buffers:4d}  {a} -> {b}: {start} -> {end}")


if __name__ == "__main__":
    main()
