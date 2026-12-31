# Physical design of FULL

How the RV32IM macro goes from RTL to GDS on sky130, what limits it, and what the numbers mean. The rules
(constraints, the definition of a clean run, noise clusters) are in section 9.1 of [spec.md](spec.md); this
document says how they were applied. TINY has its own page, [tiny.md](tiny.md).

| File | Contents |
|---|---|
| [`flow/full/config.json`](../flow/full/config.json) | the LibreLane configuration, with the reason next to every setting that is not a default |
| [`flow/full/rvp_full_top.sdc`](../flow/full/rvp_full_top.sdc) | the constraints, used for implementation and for signoff |
| [`scripts/harden.py`](../scripts/harden.py) | runs the flow, repeats the timing step until the clock latency table is right, checks every condition of a clean run |
| [`results/full/runs.tsv`](../results/full/runs.tsv) | every layout of the tables below, one row each |
| [`results/full/improvements.md`](../results/full/improvements.md) | the timing changes to the RTL, with the noise clusters before and after |
| [`results/full/final/`](../results/full/final) | the reported run: configuration, metrics, summary, slowest paths, power, equivalence, gate-level runs, and the GDS |

## 1. The reported layout

| `f_p16`, 16 ns, 45 % utilisation asked for | |
|---|---|
| Signed off at | 16 ns, 62.5 MHz, at nine corners; the slowest is 1.60 V, 100 °C with the largest wire capacitance |
| Register to register | needs 15.82 ns (63.2 MHz) |
| With a pin at one end | needs 14.83 ns, with 20 % of the period left to the outside |
| Typical transistors, 1.80 V, 25 °C | 6.5 ns of the 16 left |
| Hold | met at every corner, 0.039 ns at the least |
| Die, core | 309780 µm² (551 x 562 µm), 290,844 µm² |
| Cells | 19,371 on 169,808 µm², 58 % of the core; without fill, tap and antenna cells |
| Wire | 0.67 m |
| Errors of Magic DRC, KLayout DRC, LVS, antenna; differences between the GDS files of Magic and KLayout | 0, 0, 0, 0; 0 |
| Slew and capacitance violations at any corner | 0 |
| Netlist | proven equivalent to the RTL; simulated |
| Power | 14.9 mW running CoreMark at 16 ns, typical corner |

One layout says little about what the next one would do. Five equivalent layouts of the same RTL, this one among them, needed 15.94 ns in the median, 15.81 to
16.28, and two of them miss 16 ns. So 16 ns is the clock this RTL reaches with this flow, without a margin.

That is slightly above the 35 to 60 MHz that the specification expected. The report of the slowest path was therefore read line by
line: the clock arrives through the tree at both ends, 0.25 ns of uncertainty and the setup time of the flop are taken off, the
derating is applied to both clock paths, and every cell is the one of the 1.60 V library.

![The reported layout, every cell coloured by the block it belongs to](img/layout.png)

Blue: register file. Red: multiplier and divider. Green: CSRs. Brown: timer. Orange: fetch unit. Teal: pipeline
registers, ALU and control. Purple: clock tree and reset. White: fill and tap cells.

The layouts in the tables of sections 4 and 5 were built before the last change of `rtl/`, which is in the serial-memory bridge of TINY and not in this
macro. The reported layout was built again after it. Its netlist and its GDS, apart from the dates in the file, are the same as before.

## 2. Constraints

One clock on the pin and a virtual clock for the world outside. Every port gives 20 % of the period to the
outside. Clock uncertainty 0.25 ns, derating 5 % both ways, slew limit 0.75 ns, load limit 0.2 pF. The reset pad
and the external interrupt pad end in synchronisers and are the only inputs without a delay.

The virtual clock has the insertion delay of the real one as its latency, corner by corner. Otherwise an input
would arrive before the clock edge that is meant to capture it, by the depth of the clock tree. The table
comes from the clock report of the run itself. `harden.py` compares it after the timing step and repeats that
step with the measured values if a corner is off by more than 50 ps.

So two limits come out of each run. The register-to-register period is a property of the core. The port-limited
period is the smallest at which paths from or to a pin still fit into their 80 % (60 % for the one path that
goes from an input to an output). The headline is the larger of the two.

## 3. Wires

The first layouts met every electrical check until the wires were extracted. One then had 4,038 slew
violations at the slow corner (commit `f1555ed`). The flow estimates the capacitance of a wire from the technology LEF as long as
the wire does not exist. Those values count a plate over the substrate and leave out the coupling to
neighbouring wires.

| fF per µm (nominal) | met1 | met2 | met3 | met4 |
|---|---|---|---|---|
| technology LEF, at the default width | 0.0847 | 0.0779 | 0.0857 | 0.0759 |
| fitted from an early layout, used in the configuration | 0.182 | 0.161 | 0.213 | 0.177 |
| fitted again from the reported layout | 0.181 | 0.158 | 0.193 | 0.178 |

`scripts/wire_rc.py` makes the fit: the length of every routed net on every layer from the DEF, its capacitance
from the extracted netlist, least squares of the relative error. The values are in the configuration as `LAYERS_RC`, one set per interconnect corner. Two
early layouts of different RTL agreed within 2 %. The reported layout agrees with them as well except on met3, where it gives 9 % less,
so the flow is a little pessimistic there. Within the reported layout the fitted values estimate 90 % of the nets to between 0.87 and
1.14 of their extracted capacitance ([`wire_rc.txt`](../results/full/final/wire_rc.txt)).

Two more settings follow from the same reports. The weakest cells (`_0`) and the slow delay buffers are
excluded, because at 1.60 V they cannot drive a wire of ordinary length within the slew limit, and the slew
repair runs once more after global routing.

## 4. Timing changes to the RTL

The layout reports drove seven changes, in six steps (R holds two). The clock is given for the median of five layouts of
each version at 17 ns:

| Version | Change | Period needed | Clock against the version before |
|---|---|---|---|
| base | as verified | 22.28 ns | |
| M | carry-save adders in the multiplier | 18.40 ns | +21.1 % |
| F | forwarding selects computed one stage earlier | 17.63 ns | +4.3 % |
| T | branch target added in ID | 18.54 ns | -4.9 % |
| R | data address from its own adder; timer select no longer in the ready of the core | 18.01 ns | +3.0 %, ranges overlap |
| I | the adder of T fed directly from the instruction word | 17.19 ns | +4.7 % |
| J | data fields of the pipeline registers load without waiting for the control | 17.70 ns | -2.9 %, ranges overlap |

By the rule of the specification a change counts if the ranges are apart and the slowest path has fewer levels of logic. M and I meet both conditions. F has
separate ranges at 17 ns and no shorter path. The plan had asked for at least three changes that count, so that goal was missed.

The first change made most of the difference, and it is the only one whose ranges are apart at all three clocks that were tried. From the
baseline to J it is 26 % more clock at 17 ns, 21 % at 16 ns and 15 % at 20 ns, with the same number of cycles. What came after M moved the limit
from one path to another: J is not separated from M at any clock, and it is as fast as F within the scatter, with 2 % less cell area.

The full account, path by path, with the changes that were not made, is in
[`improvements.md`](../results/full/improvements.md).

## 5. Sweeps

Every row is one layout, so differences of less than about a nanosecond mean nothing by themselves: the clusters
moved by up to 1.5 ns between layouts of the same RTL, and the period of the pins alone by up to 2.4 ns. (Later ones, for the branch target buffer, moved by 3 ns, because another order of the source files
gave another netlist: [predictor.md](predictor.md) section 9.) Pins above the fanout limit of 10 are not
counted under "Violations"; `results/full/runs.tsv` has them (seven at most in one layout), and the reported layout has none.

**Clock**, final RTL, 45 % utilisation:

| Clock asked for | Register to register, ns | Pins, ns | Core area, µm² | Cell area, µm² | Violations |
|---|---|---|---|---|---|
| 17 ns | 16.20 | 16.76 | 290,844 | 168,958 | 2 slew |
| 16.5 ns | 15.85 | 15.15 | 290,844 | 168,982 | none |
| 16 ns | 15.82 | 14.83 | 290,844 | 169,808 | none |
| 15.5 ns | 15.85 | 15.19 | 290,844 | 171,173 | setup |
| 15 ns | 15.75 | 15.30 | 290,844 | 172,915 | setup |

Asking for less than 16.5 ns does not make this layout faster: it stays at about 15.8 ns. Other layouts of the same RTL end between 15.81
and 16.28 ns (section 1).

**Utilisation**, final RTL. "Asked for" is the ratio of the cells after synthesis to the core. The repair steps, the clock
tree and the diodes come on top, so 45 % asked for is 60 % when the layout is finished.

| Clock, utilisation asked for | Register to register, ns | Pins, ns | Core area, µm² | Cell area, µm² | Violations |
|---|---|---|---|---|---|
| 16 ns, 40 % | 15.68 | 16.04 | 327,126 | 170,968 | setup |
| 16 ns, 45 % | 15.82 | 14.83 | 290,844 | 169,808 | none |
| 16 ns, 50 % | 15.77 | 15.46 | 262,041 | 168,293 | 2 slew |
| 16 ns, 55 % | 16.20 | 14.80 | 237,851 | 169,671 | setup, 7 slew, 1 capacitance |
| 15.5 ns, 40 % | 15.88 | 15.14 | 327,126 | 171,811 | setup |
| 15.5 ns, 45 % | 15.85 | 15.19 | 290,844 | 171,173 | setup |
| 15.5 ns, 50 % | 15.69 | 15.17 | 262,041 | 170,041 | setup, 4 slew |

The utilisation changes the area and hardly the clock: from 40 to 50 % the paths between registers stay within 0.2 ns. At 50 % the
core would be 10 % smaller, but two pins are over the slew limit; at 55 % more goes wrong.

**Settings of the flow**, tried on an earlier version of the RTL:

| Setting, version R at 18 ns | Register to register, ns | Pins, ns | Core area, µm² | Cell area, µm² | Violations |
|---|---|---|---|---|---|
| as configured then (`DELAY 4`, the tool's default) | 18.96 | 16.61 | 297,035 | 172,331 | setup |
| synthesis strategy `DELAY 0` | 23.66 | 24.74 | 282,533 | 175,128 | setup, 9 slew |
| synthesis strategy `DELAY 2` | 21.53 | 18.71 | 276,013 | 175,512 | setup, 45 slew, 9 capacitance |
| synthesis strategy `AREA 0` | 30.46 | 35.14 | 259,244 | 158,460 | setup, 18 slew, 1 capacitance |
| timing-driven placement | 18.58 | 16.54 | 297,035 | 172,333 | setup, 5 slew |
| timing repair after global routing | 17.27 | 16.28 | 297,035 | 173,179 | none |
| both | 17.04 | 16.61 | 297,035 | 172,941 | 11 slew |
| `MUL_STEP` 4 | 18.88 | 17.16 | 275,772 | 161,360 | setup, 6 slew |
| `MUL_STEP` 16 | 20.71 | 20.04 | 317,014 | 183,651 | setup |

The synthesis strategy matters most, and the default, `DELAY 4`, is the best of the four that were tried. Of the two timing steps that
LibreLane leaves off by default, the repair after global routing gained 1.7 ns, a little more than the scatter. Timing-driven placement gained 0.4 ns, which is less than
the scatter. The reported layout uses both, with a second slew repair behind them (`flow/full/timing.json`).

## 6. Netlist simulation and power

**Equivalence.** `scripts/equiv.sh` proves that the routed netlist does the same as the RTL, register by register and
without a bound on the time (section 9.1 of the specification). 20 cells were then exchanged for others, one at a time, and
each of these netlists was reported as different (`results/full/final/equivalence.txt`).

**Simulation.** The testbench of the RTL runs on the netlist: 127 runs with 820,362 cycles, a complete iteration of CoreMark among
them. The pins are those of the RTL in every cycle (`gates.txt`). A second series of 126 runs has unknown values in the memory outside
the program and in ignored response fields. There the netlist shows unknown write data, strobes or write enable in 841 of 327,564
cycles, always without a request, where the RTL shows a number; section 6 of the specification explains why that is harmless. All this
is without delays. Timing rests on the static analysis alone.

**Power.** 14.9 mW at the typical corner, 1.80 V and 16 ns, from the switching of 5,000 cycles in the middle of CoreMark. The simulation
gives the activity of 99.7 % of the pins. 40.2 % of the power is in the flops, 35.1 % in the clock tree and 24.7 % in the
logic. There is no clock gating: the register file has a flop with a feedback multiplexer for each bit, and all 2,088 flops are clocked in every
cycle. That is the first thing to change for power. Glitches are not included, and neither are the memories, which are outside the macro.

## 7. What is not covered

Metal density and maximum wire length are not checked by this flow for a macro. IR drop is estimated without
activity. Crosstalk is in the timing only as capacitance to ground: there is no noise analysis. Process variation
is a flat derate. There is no scan chain. The macro has not been manufactured.
