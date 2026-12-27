# Tiny Tapeout build of TINY

How a Tiny Tapeout project is built and checked on this machine. The target, the shuttle facts
and the system are in section 10 of [spec.md](spec.md). Nothing described here submits anything.

State: milestone M7 is done. The unmodified project template goes through every step
([`../results/tiny/template.txt`](../results/tiny/template.txt)), and so does TINY
([`rv32e.txt`](../results/tiny/rv32e.txt)). Its layout also passes the stricter checks of section 4
([`rv32e_signoff.txt`](../results/tiny/rv32e_signoff.txt), [`rv32e_gates.txt`](../results/tiny/rv32e_gates.txt)).

## 1. The question

The shuttle builds a project on a hosted runner with its own action (`tt-gds-action`): harden with
LibreLane 3.1.0, package, run the gate-level test, run the precheck. The action takes LibreLane from
a container image. This machine has no container runtime, so the question for M1 was whether the
same steps run without one.

They do. `scripts/tt.sh` runs them, `scripts/setup.sh tt` installs what they need.

## 2. The route

| Piece | Shuttle's action | Here |
|---|---|---|
| Support tools | `tt-support-tools`, main branch | the same repository at the commit of the pin date |
| LibreLane 3.1.0 | container image | the Nix shell of the 3.1.0 release tag; its tools come from the project's binary cache |
| PDK | IHP `ihp-sg13cmos5l` at the action's commit | the same commit, installed with ciel |
| Precheck (KLayout, Magic) | Nix shell of `tt-support-tools/precheck` | the same |
| Gate-level test | Icarus Verilog and cocotb | the same cocotb version, the project's pinned Icarus Verilog |
| Pictures, data sheet, viewer | made | left out |

The versions are pinned in `scripts/versions.env` (`TT_*`).

The support tool has a switch for this, `--no-docker --no-venv`. Three details are needed to make it
work and are handled in `scripts/tt.sh`:

- `--no-venv` removes every directory `*/venv/*` from the PATH and then starts
  `python -m librelane`. So the tool runs from a virtual environment of its own, and the Python that
  is left on the PATH has to be the one of the LibreLane shell.
- The LibreLane shell sets `PYTHONPATH`, which would replace the tool's own packages. It is unset for
  the tool and set again, by a two-line `python` wrapper, for LibreLane.
- The tool records the commit of the project and of itself, so the copy that is built is a git
  repository with a checkout of the tools in `tt/`.

## 3. The template run

The template (`ttihp-verilog-template`) is an adder on one tile. Its RTL, configuration and test
are used as they are. One file is touched: the template leaves the title, author and description in
`info.yaml` empty, and the tools refuse a project without them, so `scripts/tt.sh` fills in
placeholders in its copy.

| Step | What it does |
|---|---|
| config | writes the LibreLane configuration from `info.yaml` |
| rtl-test | the project's cocotb test on the RTL |
| harden | LibreLane: synthesis to GDS, with DRC, LVS and timing checks |
| warnings, stats | the action's report of the run |
| package | collects GDS, LEF, netlist and parasitics as the shuttle wants them |
| gl-test | the cocotb test on the final netlist with the PDK's cell models |
| precheck | the shuttle's own acceptance check: KLayout and Magic rules, pin positions, layers, cell names, analogue pins, power |

All steps pass; the times are in the result file.

## 4. TINY

`scripts/tt_export.sh DIR` writes the Tiny Tapeout project of TINY into a directory: the RTL from
`rtl/`, the wrapper with the shuttle's pins, `info.yaml`, the configuration, the data-sheet page and a
cocotb test. The files that are not RTL come from `flow/tiny/`. The test puts the memory models of
`tb/models/` on the pins and runs the self-test firmware of `sw/tiny/`, built by `scripts/tiny_fw.sh`.
Then `scripts/tt.sh rv32e DIR` takes the project through the steps of section 3. Options of the
export set the tile count, the fetch depth, the clock and the placement density.

The configuration is the template's, with the clock at 25 MHz (40 ns) and the density at 60 %. What
was changed in it, and why, is written next to each entry in `flow/tiny/src/config.json`.

**Result** (6x2 tiles, `FETCH_DEPTH` 2, 25 MHz):

| | |
|---|---|
| Steps of the shuttle's build | all pass, the gate-level test and the precheck included |
| Die, core | 1289 x 314 µm, 392,988 µm² |
| Cells | 259,610 µm², 66.1 % of the core; 1,548 flops |
| Setup | 21.3 ns of 40 left at the slow corner, 1.08 V and 125 °C |
| Hold | met at the three corners, 0.111 ns at the least |
| DRC (routing, Magic, KLayout), LVS, antenna, difference between the two GDS writers | 0 |
| Slew and capacitance violations at any corner | 0 |
| Netlist, and netlist with the delays of the layout | the outputs of the RTL in all 226,195 cycles of the firmware test |
| Power | 3.4 mW at the typical corner, estimated without activity |

The build ran on a hosted runner, with the script of section 2 and not with the shuttle's action. The delays of the layout are those of the
typical corner, of wires and cells; the simulator makes no setup and hold checks, which are left to the timing analysis.

The second fetch entry fits, so the product has it: with quad reads, straight-line code takes 17 cycles per instruction instead of 19
([bridge.md](bridge.md)).

**The first layout was not accepted**, although it went through every step of the shuttle's build: 15 pins exceeded the slew
limit at the slow corner. The limit stayed as it was. The repair had not seen them, because until the wires are
routed the flow estimates their capacitance from the technology LEF, which knows nothing about neighbouring wires.
`scripts/wire_rc.py` compares with the extraction of the finished layout: 0.15 to 0.20 fF per micrometre on Metal2 to Metal4 where the
LEF gives little more than half of that. More margin alone did not help (a second layout, with a larger margin, had 13 violations). The
configuration now carries the fitted values.

**Three more were refused after the bridge got its longer start-up.** They went through the steps of the shuttle, except the second, which LibreLane itself
stopped. None of the limits was changed; the repair steps got more room:

| What was wrong | Why | Setting |
|---|---|---|
| two nets with nine loads, the cells allow eight | the repair fills nets up to the limit, and the antenna step behind it adds a diode, which counts as a load | place and route aims at seven (`flow/tiny/src/pnr.sdc`), the last timing analysis checks against eight |
| hold missed by 0.03 ns on one path at the fast corner | routing and the slew repair used up the 0.1 ns that the repair after the clock tree leaves | 0.2 ns |
| one net over the slew limit at the slow corner | the repair judges slew at the typical corner with a margin of 25 %; at the slow corner a cell is up to 1.65 times slower, which takes 40 % | 45 % |

**Checks that the shuttle does not make.** `scripts/tt_rv32e.sh` runs the whole of it: export, the
shuttle's steps, and then two scripts of this project.

- `scripts/tt_signoff.py` runs KLayout's full rule deck and antenna deck and the comparison of the two
  GDS writers, and requires zero for every count of spec section 9.1, slew, capacitance and fanout included. It also
  reads the timing reports: recovery and removal, inputs and endpoints without a constraint, nets without parasitics. The
  pins that are connected to nothing have to be exactly the five inputs of the template that the design
  has no use for: `ena` and the input side of the four pins that are always outputs.
- `scripts/tt_gates.sh` runs the firmware test on the RTL, on the final netlist, and on the netlist with
  the delays of the layout, wires included, and compares the chip's outputs in every clock cycle. A delay that the
  simulator cannot place is a failure.

## 5. What this does not show

- The shuttle's runner builds from a clean checkout in its container. A layout made here can differ
  from the one made there, although versions and inputs are the same. The run that would count for a
  submission is the one of the action in a project repository made from the shuttle's template. That has
  not been set up.
- The estimate of the cell area against the tiles is one placement's. A build with another fetch depth
  or density has to be checked by itself.
