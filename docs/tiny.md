# Tiny Tapeout build of TINY

How a Tiny Tapeout project is built and checked on this machine. The target, the shuttle facts
and the system are in section 10 of [spec.md](spec.md). Nothing described here submits anything.

State: milestone M7, in progress. The unmodified project template goes through every step
([`../results/tiny/template.txt`](../results/tiny/template.txt)). TINY has a first layout that is
not clean yet (section 4); it has no result file, because it is not the one that will be reported.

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

**First layout** (6x2 tiles, `FETCH_DEPTH` 1, with the template's repair margins): 17,493 cells on
238,958 um2, 60.8 % of the core area. Routing ended without DRC violations and without antenna
violations. Setup and hold are met at the three corners of the PDK, with at least 19.7 ns of setup
slack in 40 ns and 0.09 ns of hold slack. It is not accepted, for one reason: 15 pins exceed the slew
limit at the slow corner, the worst by 32 %. The limit stays as it is. The repair works on estimated
wires with a margin of 20 %, which was too little here, so the configuration now has a margin of 40 %
and a second repair after global routing.

**Fetch depth.** The setup slack and the free area leave room for the second fetch entry, which saves
about 8 % of the cycles from the serial flash (specification, section 10.2). The next build uses it.

## 5. What this does not show

- The shuttle's runner builds from a clean checkout in its container. A layout made here can differ
  from the one made there, although versions and inputs are the same. The run that would count for a
  submission is the one of the action in the project's public repository, which M7 can set up without
  submitting.
- The estimate of the cell area against the tiles is one placement's. A build with another fetch depth
  or density has to be checked by itself.
