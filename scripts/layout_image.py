#!/usr/bin/env python3
"""Picture of a finished FULL layout for the README: every standard cell at its place, coloured by block.

  layout_image.py NAME OUT.png [--size PIXELS] [--save FILE]

NAME is a run of scripts/harden.py. The place and size of every cell come from the final DEF and the
library's LEF. Synthesis flattens the design, so only the flops still say which block they belong to
(the name of the net on Q). A logic cell gets the colour of the flops its output reaches first; that
is an attribution for the picture, not a measurement. Prints the area of each colour, --save also writes it.
"""
import argparse
import collections
import os
import pathlib
import re
import struct
import zlib

WORK = pathlib.Path(os.environ["RVP_WORK"]) / "full"
LEF = pathlib.Path(os.environ["PDK_ROOT"]) / "sky130A/libs.ref/sky130_fd_sc_hd/lef/sky130_fd_sc_hd.lef"
BLOCKS = [  # name, pattern of the flop's Q net, colour
    ("register file", r"u_regfile", (78, 121, 167)),
    ("multiply/divide", r"u_muldiv", (225, 87, 89)),
    ("CSRs", r"u_csr", (89, 161, 79)),
    ("timer", r"u_timer", (156, 117, 95)),
    ("fetch", r"u_fetch|id_pc|id_insn|imem", (242, 142, 43)),
    ("pipeline registers and control", r".", (118, 183, 178)),
]
OTHER = ("clock tree, reset, buffers without a block", (176, 122, 161))
FILL = re.compile(r"fill|decap|tap|diode")
OUTPUT = re.compile(r"^(X|Y|Q|Q_N|HI|LO|COUT|SUM|COUT_N|GCLK)$")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name")
    ap.add_argument("out")
    ap.add_argument("--size", type=int, default=1100)
    ap.add_argument("--save", type=pathlib.Path)
    args = ap.parse_args()
    final = WORK / args.name / "runs/run/final"
    sizes = {m.group(1): (float(m.group(2)), float(m.group(3)))
             for m in re.finditer(r"MACRO (\S+).*?SIZE\s+([\d.]+)\s+BY\s+([\d.]+)", LEF.read_text(), re.S)}
    text = next(final.glob("def/*.def")).read_text()
    dbu = int(re.search(r"UNITS DISTANCE MICRONS (\d+)", text).group(1))
    x0, y0, x1, y1 = (int(v) for v in re.search(r"DIEAREA \( (\S+) (\S+) \) \( (\S+) (\S+) \)", text).groups())
    place = {m.group(1): (m.group(2), int(m.group(3)), int(m.group(4)))
             for m in re.finditer(r"^\s*- (\S+) (sky130_\S+).*?(?:PLACED|FIXED) \( (\d+) (\d+) \)", text, re.M)}

    # Cells and their pins from the final netlist
    driver, sinks, block = {}, collections.defaultdict(list), {}
    for m in re.finditer(r"^\s*(sky130_\w+) (\S+) \((.*?)\);", next(final.glob("nl/*.nl.v")).read_text(), re.M | re.S):
        cell, name = m.group(1), m.group(2).lstrip("\\")
        for pin, net in re.findall(r"\.(\w+)\(\s*\\?([^\s)]+)\s*\)", m.group(3)):
            if OUTPUT.match(pin):
                driver[name] = driver.get(name, []) + [net]
                if "__df" in cell or "__ed" in cell:
                    block.setdefault(name, next(i for i, b in enumerate(BLOCKS) if re.search(b[1], net)))
            else:
                sinks[net].append(name)
    # Backwards from the flops: a cell without a colour takes the most frequent one among its readers.
    todo = [n for n in driver if n not in block]
    while todo:
        found = {}
        for n in todo:
            c = collections.Counter(block[r] for net in driver[n] for r in sinks[net] if r in block)
            if c:
                found[n] = c.most_common(1)[0][0]
        if not found:
            break
        block.update(found)
        todo = [n for n in todo if n not in found]

    n = args.size
    scale = n / max(x1 - x0, y1 - y0)
    w, h = round((x1 - x0) * scale), round((y1 - y0) * scale)
    image = [bytearray(b"\xff" * (3 * w)) for _ in range(h)]
    area = collections.Counter()
    for name, (cell, x, y) in place.items():
        if FILL.search(cell):
            continue
        cw, ch = sizes[cell]
        clock = re.match(r"clkbuf_|clkload|delaybuf", name)
        label, colour = OTHER if clock or name not in block else (BLOCKS[block[name]][0], BLOCKS[block[name]][2])
        area[label] += cw * ch
        left, right = round((x - x0) * scale), max(round((x - x0 + cw * dbu) * scale) - 1, round((x - x0) * scale) + 1)
        low, high = round((y - y0) * scale), max(round((y - y0 + ch * dbu) * scale) - 1, round((y - y0) * scale) + 1)
        for row in range(max(h - high, 0), h - low):
            image[row][3 * left:3 * right] = bytes(colour) * (right - left)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    pathlib.Path(args.out).write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + bytes(r) for r in image), 9)) + chunk(b"IEND", b""))
    total = sum(area.values())
    colours = dict([(b[0], b[2]) for b in BLOCKS] + [OTHER])
    lines = [f"{args.name}: die {(x1 - x0) / dbu:.0f} x {(y1 - y0) / dbu:.0f} um; cell area by block, without fill, decap, tap and diode cells",
             *(f"  #{'%02x%02x%02x' % colours[label]}  {label:44s} {a:9.0f} um2 {100 * a / total:5.1f} %" for label, a in area.most_common())]
    print("\n".join(lines))
    if args.save:
        args.save.write_text("# Written by scripts/layout_image.py. A flop belongs to the block its output net is named after; a logic cell to\n"
                             "# the block of the flops it reaches first, which is an attribution and not a measurement.\n"
                             + "\n".join(lines) + "\n", encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
