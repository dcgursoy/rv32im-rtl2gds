#!/usr/bin/env python3
"""Capacitance per micrometre of wire, fitted from an extracted layout.

  wire_rc.py RUN_DIR [--json]      RUN_DIR: a LibreLane run, for example $RVP_WORK/full/NAME/runs/run

Before the wires are routed, place and route estimates their capacitance from their length. By default the
flow takes the values of the technology LEF, which leave out the coupling to neighbouring wires. This script
takes the length of every routed net on every layer from the DEF and its capacitance from the extracted netlist
of each interconnect corner, and finds for each layer the capacitance per micrometre that explains the nets
best: least squares of the relative error. --json prints the result as LibreLane's LAYERS_RC (pF/um and
kohm/um), with the resistances of the LEF, for flow/full/config.json and flow/tiny/src/config.json.
"""
import argparse
import json
import pathlib
import re


def resistances(path):
    """{routing layer: ohm per micrometre at its default width} of a technology LEF."""
    found = {}
    for layer, body in re.findall(r"^LAYER (\S+)\n(.*?)^END \1", path.read_text(), re.M | re.S):
        width, res = re.search(r"^\s*WIDTH\s+([\d.]+)", body, re.M), re.search(r"RESISTANCE\s+RPERSQ\s+([\d.eE+-]+)", body)
        if re.search(r"TYPE\s+ROUTING", body) and width and res:
            found[layer] = float(res.group(1)) / float(width.group(1))
    return found


def lengths(path, layers):
    """{net: [micrometres on each layer]} from the NETS section of a routed DEF."""
    text = path.read_text()
    dbu = int(re.search(r"^UNITS DISTANCE MICRONS (\d+)", text, re.M).group(1))
    body = text[re.search(r"^NETS \d+", text, re.M).end():text.index("\nEND NETS")]
    result = {}
    for net in re.split(r"\n\s*- ", body)[1:]:
        total = dict.fromkeys(layers, 0)
        for layer, points in re.findall(r"(?:ROUTED|NEW) (\w+)(?: TAPER)? ((?:\( [^)]* \)\s*)+)", net):
            at = None
            for x, y in re.findall(r"\( (\S+) (\S+)(?: \d+)? \)", points):
                new = (at[0] if x == "*" else int(x), at[1] if y == "*" else int(y))
                if at and layer in total:
                    total[layer] += abs(new[0] - at[0]) + abs(new[1] - at[1])
                at = new
        result[net.split(None, 1)[0].replace("\\", "")] = [v / dbu for v in total.values()]
    return result


def capacitances(path):
    """{net: picofarad} of an extracted netlist. The pins of the cells are not part of it."""
    text = path.read_text()
    assert "*C_UNIT 1 PF" in text
    names = dict(re.findall(r"^(\*\d+) (\S+)$", text.split("*NAME_MAP")[1].split("*D_NET")[0], re.M))
    return {names[i].replace("\\", ""): float(c) for i, c in re.findall(r"^\*D_NET (\*\d+) (\S+)", text, re.M)}


def fit(rows, values):
    """Least squares of the relative error, by the normal equations."""
    n = len(rows[0])
    m = [[sum(r[i] * r[j] / v ** 2 for r, v in zip(rows, values)) for j in range(n)] + [sum(r[i] / v for r, v in zip(rows, values))] for i in range(n)]
    for i in range(n):
        p = max(range(i, n), key=lambda k: abs(m[k][i]))
        m[i], m[p] = m[p], m[i]
        for k in range(n):
            if k != i:
                f = m[k][i] / m[i][i]
                m[k] = [a - f * b for a, b in zip(m[k], m[i])]
    return [m[i][n] / m[i][i] for i in range(n)]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run", type=pathlib.Path)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    rcx = max(args.run.glob("*-openroad-rcx"), key=lambda p: int(p.name.split("-")[0]))
    lefs = json.loads((rcx / "config.json").read_text())["TECH_LEFS"]
    ohm = resistances(pathlib.Path(lefs.get("nom_*") or lefs["*"]))
    wires = lengths(pathlib.Path(json.loads((rcx / "state_in.json").read_text())["def"]), ohm)
    used = [i for i, layer in enumerate(ohm) if sum(w[i] for w in wires.values()) > 0.01 * sum(map(sum, wires.values()))]
    layers = [list(ohm)[i] for i in used]
    table = {}
    for spef in sorted(rcx.glob("*/*.spef")):
        corner = spef.parent.name.rstrip("_*")
        cap = {n: c for n, c in capacitances(spef).items() if sum(wires.get(n, [0])) > 10}
        rows, values = [[wires[n][i] for i in used] for n in cap], list(cap.values())
        c = fit(rows, values)
        table[f"{corner}_*"] = {layer: {"res": round(ohm[layer] / 1000, 8), "cap": round(v, 7)} for layer, v in zip(layers, c)}
        if not args.json:
            est = [sum(a * b for a, b in zip(r, c)) for r in rows]
            ratio = sorted(e / v for e, v in zip(est, values))
            print(f"{corner}: {len(rows)} nets above 10 um, {sum(map(sum, rows)) / 1000:.0f} mm, {sum(values):.1f} pF extracted, {sum(est):.1f} pF with "
                  + ", ".join(f"{layer} {1000 * v:.4f}" for layer, v in zip(layers, c)) + " fF/um")
            print(f"     estimate over extracted: median {ratio[len(ratio) // 2]:.2f}, 5 % of the nets below {ratio[len(ratio) // 20]:.2f}, 5 % above {ratio[-(len(ratio) // 20)]:.2f}")
    if args.json:
        print(json.dumps(table, indent=2))


if __name__ == "__main__":
    main()
