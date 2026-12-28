"""Vivado's simulator (2025.2.1) reads the delay file of a routed netlist without a complaint and does not use all of it.
Measured on small models (docs/bugs.md, entry 19):
  - wires into the bits of a bus pin have no delay;
  - of a bus only bit 0 has setup and hold checks;
  - in a carry chain cell most paths get the delay of another path;
  - the two limits of the check that a reset ends early enough before the clock, and late enough after it, are swapped;
  - two cells that drive bits of one bus and switch in the same picosecond can both get the delay of one of them;
  - cells of the same type and name in different modules share the delays of their wires;
  - with the smallest delays the checks use the loosest limits.
convert() moves the first three from the delay file into the netlist, as instances of rvp_bus_pins.sv and rvp_carry4.sv,
swaps the limits of the fourth, gives each cell of the fifth a net of its own, and uses the strictest limits in both cases.
It stops if a single wire, path or limit does not find its place, or if two cells have the same type and name.

What remains, of the simulator and of the vendor's models: a negative limit counts as 0, so a change that is allowed just after the
clock would be reported (a wrong alarm, not a missing one). A flop does not check the end of its preset while D is 0, its
synchronous reset while CE or D is 0, and D after CE has fallen. The timing analysis covers these."""
import collections
import re

# The bus pins of a block RAM that can have a wire: width, clock and enable.
RAM_PINS = {"ADDRARDADDR": (16, "CLKARDCLK", "ENARDEN"), "DIADI": (32, "CLKARDCLK", "ENARDEN"), "WEA": (4, "CLKARDCLK", "ENARDEN"),
            "ADDRBWRADDR": (16, "CLKBWRCLK", "ENBWREN"), "DIBDI": (32, "CLKBWRCLK", "ENBWREN"), "WEBWE": (8, "CLKBWRCLK", "ENBWREN")}
CARRY_IN = [f"S[{i}]" for i in range(4)] + [f"DI[{i}]" for i in range(4)] + ["CI", "CYINIT"]      # the order in rvp_carry4.sv
CARRY_OUT = [f"O[{i}]" for i in range(4)] + [f"CO[{i}]" for i in range(4)]
NUMBERS = r"\( *([-\d.:]+)\)"


def matters(pin, out):
    """Whether an output of a carry cell depends on an input."""
    i, j = CARRY_IN.index(pin), CARRY_OUT.index(out)
    return i >= 8 or i % 4 < j % 4 or i == j % 4 or (i == j % 4 + 4 and j >= 4)


def need(condition, text):
    if not condition:
        raise SystemExit(f"explicit_delays.py: {text}")


def convert(netlist, sdf, late):
    """late: the largest of the three delays, else the smallest. The limits are the strictest in both cases.
    Returns the netlist, the delay file and the numbers of things that were treated."""
    def values(*texts):
        return [float(x) for x in ":".join(texts).split(":")]
    pick = max if late else min
    plain = lambda name: name.replace("\\", "")
    kind = {}                                       # of each cell of the delay file
    for m in re.finditer(r'^\(CELL *\n +\(CELLTYPE "(\w+)"\)\n +\(INSTANCE (\S+)\)', sdf, re.M):
        kind[plain(m.group(2))] = m.group(1)
    in_netlist = collections.Counter(re.findall(r"^  ([A-Z][A-Z0-9_]+) (?=#\(|\\|\w|$)", netlist, re.M))
    need(in_netlist == collections.Counter(kind.values()), "netlist and delay file do not have the same cells")
    same = [k for k, n in collections.Counter((t, name.rsplit("/", 1)[-1]) for name, t in kind.items()).items() if n > 1]
    need(not same, f"two cells with the same type and name: {same[:1]}")

    # The wires: those into carry cells and into the bus pins of RAMs leave the file, the others stay.
    ram_wires, carry_wires, clocks = {}, {}, {}

    def one_wire(m):
        cell, pin, rise, fall = m.groups()
        cell, delay = plain(cell), pick(values(rise, fall))
        bus = re.fullmatch(r"(\w+)\[(\d+)\]", pin)
        if kind.get(cell) == "CARRY4":
            carry_wires[cell, pin] = delay
            return ""
        if kind.get(cell) == "RAMB36E1" and bus:
            ram_wires.setdefault((cell, bus.group(1)), {})[int(bus.group(2))] = delay
            return ""
        need(cell in kind and not bus, f"wire into {cell}/{pin} is not known")
        if pin in ("CLKARDCLK", "CLKBWRCLK", "C"):
            clocks[cell, pin] = delay
        return m.group(0)
    wires = sdf.count("(INTERCONNECT ")
    sdf, found = re.subn(rf"^ *\(INTERCONNECT \S+ (\S+)/([\w\[\]]+) {NUMBERS} {NUMBERS}\)\n", one_wire, sdf, flags=re.M)
    moved = len(carry_wires) + sum(map(len, ram_wires.values()))
    need(moved and found == wires == moved + sdf.count("(INTERCONNECT "), "a wire has a form that is not known")
    need(all(pin in CARRY_IN for _, pin in carry_wires) and all(pin in RAM_PINS for _, pin in ram_wires), "a wire goes to a pin that is not known")

    # The delays of the carry cells, which leave the file, and the limits at the bus pins of the RAMs.
    paths, limits = {}, {}

    def one_carry(m):
        cell, lines = plain(re.search(r"\(INSTANCE (\S+)\)", m.group(0)).group(1)), 0
        for pin, out, rise, fall in re.findall(rf"\(IOPATH (\S+) (\S+) {NUMBERS} {NUMBERS}\)", m.group(0)):
            need(matters(pin, out) and (cell, out, pin) not in paths, f"path {pin} to {out} of {cell} is not known")
            paths[cell, out, pin] = pick(values(rise, fall))
            lines += 1
        need(lines and lines == m.group(0).count("(IOPATH ") and "TIMINGCHECK" not in m.group(0), f"{cell} has a line that is not known")
        return ""

    def one_ram(m):
        cell = plain(re.search(r"\(INSTANCE (\S+)\)", m.group(0)).group(1))
        check = re.compile(rf"^ *\(SETUPHOLD \(\w+ (\w+)\[\d+:0\]\) \(posedge (\w+)\) {NUMBERS} {NUMBERS}\)\n", re.M)
        for port, clk, setup, hold in check.findall(m.group(0)):
            old = limits.get((cell, port), (clk, 0, 0))
            limits[cell, port] = (clk, max(old[1], *map(round, values(setup))), max(old[2], *map(round, values(hold))))
        return check.sub("", m.group(0))
    sdf = re.sub(r'^\(CELL *\n +\(CELLTYPE "CARRY4"\)\n.*?^\)\n', one_carry, sdf, flags=re.M | re.S)
    sdf = re.sub(r'^\(CELL *\n +\(CELLTYPE "RAMB36E1"\)\n.*?^\)\n', one_ram, sdf, flags=re.M | re.S)
    # The file has (recovery) (removal), the simulator takes them for (removal) (recovery).
    resets = sdf.count("(RECREM ")
    sdf, swapped = re.subn(rf"(\(RECREM \(negedge \w+\) \(posedge C\)) {NUMBERS} {NUMBERS}\)", r"\1 (\3) (\2))", sdf)
    need(resets == swapped == sum(k in ("FDCE", "FDPE") for k in kind.values()), "a reset check has a form that is not known")

    # The limits that stay in the file. Each flop needs its clock wire and its check of D, also if a file is cut short.
    lines = sdf.count("(SETUPHOLD ") + swapped + sdf.count("(WIDTH ") + sdf.count("(PERIOD ")
    sdf, strict = re.subn(r"^( *\((?:SETUPHOLD|RECREM|WIDTH|PERIOD) .*\)) *$",
                          lambda m: re.sub(NUMBERS, lambda n: "({0}:{0}:{0})".format(max(values(n.group(1)))), m.group(1)), sdf, flags=re.M)
    need(strict == lines, "a limit has a form that is not known")
    flops = {cell for cell, k in kind.items() if k.startswith("FD")}
    checked = {plain(m.group(1)) for m in re.finditer(r"\(INSTANCE (\S+)\)(?:(?!\(CELL).)*?\(SETUPHOLD \(posedge D\) \(posedge C\)", sdf, re.S)}
    need(flops == {cell for cell, pin in clocks if pin == "C"} == checked & flops, "a flop has no clock wire or no check")

    # Where each module of the netlist is. Each one is used once.
    texts = {m.group(1): m.group(0) for m in re.finditer(r"^module (\w+).*?^endmodule", netlist, re.M | re.S)}
    where, todo = {"rvp_fpga_top": ""}, ["rvp_fpga_top"]
    while todo:
        parent = todo.pop()
        for module, inst in re.findall(r"^  (rvp_\w+) (\\\S+|\w+) *$", texts[parent], re.M):
            need(module not in where, f"{module} is in the netlist twice")
            where[module] = where[parent] + plain(inst) + "/"
            todo.append(module)
    counts = collections.Counter()

    def one_carry_cell(m, path):
        name, cell = m.group(1), path + plain(m.group(1).strip())
        rows, used = [], 0
        for j, out in enumerate(CARRY_OUT):
            row = {pin: paths.pop((cell, out, pin)) for pin in CARRY_IN if (cell, out, pin) in paths}
            used |= bool(row) << j
            counts["paths"] += len(row)
            row = [f"16'd{round(row[p] + carry_wires.get((cell, p), 0))}" if p in row else "16'hffff" for p in CARRY_IN]
            rows.append("{" + ",".join(reversed(row)) + "}")
        need(used, f"{cell} has no path")
        for pin in CARRY_IN:
            counts["wires"] += carry_wires.pop((cell, pin), None) is not None
        return f"  rvp_carry4 #(.USED(8'd{used}), .DELAY({{{','.join(reversed(rows))}}})) {name}"

    def one_ram_cell(m, path):
        head, name, body = m.groups()
        cell, extra = path + plain(name.strip()), ""

        def connected(port):
            found = re.findall(rf"(?<=\.){port}\((.*)\)(?=,$|\);$)", body, re.M)
            need(len(found) == 1, f"pin {port} of {cell} not found")
            return found[0]
        for port, (width, clk, enable) in RAM_PINS.items():
            bits = ram_wires.pop((cell, port), {})
            need(len(bits) + connected(port).count("1'b") == width, f"not every bit of {cell}/{port} is a constant or has a wire")
            if not bits:
                continue
            same_clock, setup, hold = limits[cell, port]
            need(same_clock == clk and max(bits) < width and setup + hold > 0, f"{cell}/{port} is not as expected")
            old, new = connected(port), "\\" + f"{plain(name.strip())}/{port} "
            delay = ",".join(f"16'd{round(bits.get(i, 0))}" for i in reversed(range(width)))
            extra += (f"  wire [{width - 1}:0] {new};\n"
                      f"  rvp_bus_pins #(.WIDTH({width}), .DELAY({{{delay}}}), .CLOCK_DELAY({round(clocks[cell, clk])}), .SETUP({setup}), .HOLD({hold})) "
                      f"{new[:-1]}/pins (.I({old}), .C({connected(clk)}), .EN({connected(enable)}), .O({new}));\n")
            body = body.replace(f".{port}({old})", f".{port}({new})")
            counts["wires"] += len(bits)
            counts["pins"] += 1
        return extra + head + name + body

    def one_output(m):
        """A cell that drives a bit of a bus gets a net of its own and an assignment."""
        pin, bit = m.group(2), m.group(3)
        alone = f"\\{plain(m.group(1).strip())}/{pin}_alone "
        counts["outputs"] += 1
        whole = m.group(0)[:m.start(3) - m.start(0)] + alone + m.group(0)[m.end(3) - m.start(0):]
        return f"  wire {alone};\n  assign {bit} = {alone};\n{whole}"

    ram = re.compile(r"^(  RAMB36E1 (?:#\(\n(?:    \..*\n)*?    )?)(\\\S+ |\w+)( *\n(?:.*\n)*?.*\)\);$)", re.M)
    single = re.compile(r"^  (?:LUT\d|MUXF\d|FD\w+|BUFG|IBUF|OBUF) (?:#\(\n(?:    \..*\n)*?    )?(\\\S+ |\w+) *\n"
                        r"(?:(?!.*\);$).*\n)*?.*?\.(O|Q)\(((?:\\\S+ |\w+)\[\d+\])\)", re.M)
    carry = re.compile(r"^  CARRY4 (\\\S+ |\w+)", re.M)
    for module, path in where.items():
        text = single.sub(one_output, texts[module])
        cells = re.sub(r"^  rvp_\w+ (?:\\\S+|\w+) *\n(?:.*\n)*?.*\);$", "", text, flags=re.M)          # without the modules
        need(re.search(r"\.[OQ]\((?:\\\S+ |\w+)\[\d+\]\)", cells) is None, "a cell still drives a bit of a bus")
        text = carry.sub(lambda m: one_carry_cell(m, path), ram.sub(lambda m: one_ram_cell(m, path), text))
        netlist = netlist.replace(texts[module], text)
    left = [*ram_wires, *carry_wires, *paths]
    need(not left and counts["wires"] == moved, f"not in the netlist: {left[:1]}")
    need(re.search(r"^  CARRY4 ", netlist, re.M) is None, "a carry cell was not replaced")
    return netlist, sdf, dict(counts, resets=resets)
