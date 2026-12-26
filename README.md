# rv32im-rtl2gds

A five-stage RV32IM RISC-V core written from scratch in SystemVerilog, verified with simulation,
lockstep comparison against a reference model and formal checks, and to be taken through an
open-source RTL-to-GDS flow in two configurations built from one codebase.

**Status: work in progress.** The core is written and verified: RV32IM or RV32E with machine-mode
CSRs, traps and interrupts. Both configurations have been through place and route, and neither layout
is signed off yet. [PROGRESS.md](PROGRESS.md) says which milestone is done and where its evidence is.

| | |
|---|---|
| [docs/spec.md](docs/spec.md) | The specification the RTL is written against: architecture, interfaces, pipeline, hazard table, verification and physical-design plans. |
| [rtl/](rtl) | The core, the timer block, the FULL macro, and the TINY system with its serial-memory bridge. |
| [docs/verification.md](docs/verification.md) | Which tests run, what applies to this core and the results. |
| [docs/formal.md](docs/formal.md) | What is proven, what is checked to a bounded depth only, and under which assumptions. |
| [docs/coverage.md](docs/coverage.md) | What the tests reach, and every point they do not, with the reason. |
| [docs/bridge.md](docs/bridge.md) | The bridge from the core's two memory interfaces to one serial flash and two serial RAMs. |
| [docs/tiny.md](docs/tiny.md) | How a Tiny Tapeout project is built and checked here. Nothing is submitted. |
| [docs/bugs.md](docs/bugs.md) | The bug log: symptom, root cause, fix, and the test that catches it. |
| [docs/review/](docs/review) | Findings of the independent reviews of the specification and of the RTL, with verdicts. |
| [results/](results) | The recorded runs. Each file names the RTL it belongs to. |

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
