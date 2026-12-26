# rv32im-rtl2gds

A five-stage RV32IM RISC-V core written from scratch in SystemVerilog, to be verified with
simulation, lockstep comparison against a reference model and bounded formal checks, and
taken through an open-source RTL-to-GDS flow in two configurations built from one codebase.

**Status: work in progress.** The specification is approved and the RTL is being written.
There are no results yet. What exists:

| | |
|---|---|
| [docs/spec.md](docs/spec.md) | The specification the RTL will be written against: architecture, interfaces, pipeline, hazard table, verification and physical-design plans. |
| [docs/review/](docs/review) | Findings of the two independent reviews of the specification, with verdicts, and a reviewer's cycle model of the control rules. |
| [scripts/setup.sh](scripts/setup.sh) | Rebuilds the whole tool environment from pinned versions ([scripts/versions.env](scripts/versions.env)). |
| [PROGRESS.md](PROGRESS.md) | Where the work stands and how to resume it. |
| [docs/bugs.md](docs/bugs.md) | The bug log (empty until there is something to break). |

This README is replaced at the end of the project by the real one: block diagram, layout
image, results table and limitations. Until then it makes no claims about the design.

## Planned configurations

| | FULL | TINY |
|---|---|---|
| ISA | RV32IM, Zicsr, Zifencei, machine mode | RV32E, Zicsr, Zifencei, machine mode |
| Target | standalone hard macro, sky130 | a Tiny Tapeout block with external serial memory |

## Tools

Verilator 5.054, Icarus Verilog 13.0, SBY with Yosys and SMT solvers (OSS CAD Suite),
riscv-formal, Spike, Sail, the RISC-V architecture tests (ACT4), xPack RISC-V GCC 15.2,
LibreLane 3.1.1 with OpenROAD, Magic, Netgen and KLayout, the sky130 and IHP open PDKs.
Exact versions and commits are in [scripts/versions.env](scripts/versions.env).

```sh
bash scripts/setup.sh      # Ubuntu 24.04, about an hour, about 12 GB
make env                   # print what is installed and compare with the pins
```

## Licence

Apache License 2.0, see [LICENSE](LICENSE).
