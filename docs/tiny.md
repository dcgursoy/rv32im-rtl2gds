# Tiny Tapeout build of TINY

How a Tiny Tapeout project is built and checked on this machine. The target, the shuttle facts
and the system are in section 10 of [spec.md](spec.md). Nothing described here submits anything.

State: milestone M1. The unmodified project template goes through every step
([`../results/tiny/template.txt`](../results/tiny/template.txt)). TINY itself follows in M7.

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

## 4. What this does not show

- The shuttle's runner builds from a clean checkout in its container. A layout made here can differ
  from the one made there, although versions and inputs are the same. The run that would count for a
  submission is the one of the action in the project's public repository, which M7 can set up without
  submitting.
- The template is tiny. Whether TINY closes at 12 tiles is for M7.
