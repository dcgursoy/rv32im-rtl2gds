# Top-level entry points. Run inside Linux (WSL2 Ubuntu 24.04 on the development machine).
#
#   make setup       rebuild the tool environment from scripts/versions.env
#   make env         print tool versions and compare them with the pins
#   make test        run every test that exists at the current milestone
#   make quick       the part of `make test` without the long runs: half an hour of simulation, then the proofs, an hour with three jobs
#   make ci          the part of `make quick` that a hosted runner does on every push
#   make reproduce   regenerate every number under results/ (days, because of `make layouts`), except
#                    results/fpga/, results/predictor/arty*.txt and results/cache/fpga.txt, which need Vivado:
#                    `make fpga` for the first two, `bash scripts/cache.sh fpga --save` for the third
#
# Each milestone adds its tests to `test` and its numbers to `reproduce`; nothing is ever
# removed from them. PROGRESS.md says what exists.

SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

.PHONY: help setup env selftest limits formal-smoke lint paths unit sim system rvtests act4 random compiled regression bench coverage faults props muldiv formal synth gds layouts tt-template tt-rv32e fpga-sim fpga freertos freertos-quick cache cache-quick cache-bench cache-faults predictor ci test quick reproduce

help:
	@sed -n '3,10p' Makefile | sed 's/^# //'

setup:
	bash scripts/setup.sh

# Every tool present and at its pinned version. Writes results/env/tool_versions.txt.
env:
	bash scripts/check_env.sh

# The tools work end to end on a small non-processor design and a 20-line program, and the
# SystemVerilog subset of docs/spec.md section 7 is accepted by all of them.
# Writes results/env/selftest.txt.
selftest:
	bash scripts/selftest/run.sh

# The memory ceiling that scripts/env.sh puts on all jobs together (scripts/limit.sh), and that a killed run counts as not run.
limits:
	bash scripts/limit_test.sh

# riscv-formal's own reference core through the pinned formal tools (several minutes).
# Writes results/env/riscv_formal_smoke.txt.
formal-smoke:
	bash scripts/selftest/riscv_formal_smoke.sh

# Block-level tests under Verilator and Icarus Verilog.
unit:
	bash scripts/unit.sh

# The RTL without a warning in every legal configuration.
lint:
	bash scripts/lint.sh
	python3 scripts/docs_check.py

# Combinational paths from inputs to outputs, taken from a netlist, are exactly the documented
# ones (docs/spec.md sections 4.6 and 4.8). Writes results/synth/comb_paths.txt.
paths:
	bash scripts/comb_paths.sh --save

# Directed tests in every configuration and memory mode, a short random run, and the checks of
# the checkers (docs/verification.md section 5).
sim:
	bash scripts/sim.sh directed
	bash scripts/sim.sh random --seeds 1:21
	bash scripts/sim.sh random --configs btb btbx --seeds 1:21
	bash scripts/sim.sh inject
	bash scripts/sim.sh xsim
	bash scripts/sim.sh pins
	bash scripts/sim.sh midreset

# The TINY system with models of its serial memories: firmware self-test and compiled programs on
# every board, random programs in lockstep (docs/verification.md section 5.6).
system:
	bash scripts/sim.sh system $(SYSTEM_ARGS)
	bash scripts/sim.sh random --configs sys1 sys2 --seeds 1:6

# riscv-tests on FULL.
rvtests:
	bash scripts/sim.sh rvtests

# Architecture tests (ACT4): I and Zifencei on FULL, group E on both TINY configurations.
act4:
	bash scripts/act4.sh full
	bash scripts/act4.sh tiny

# Formal verification (docs/formal.md). props: project-owned properties proven by induction,
# and seeded faults that they have to find, about a quarter of an hour. muldiv: the multiply/divide unit
# against the operators at 8 bits, five minutes. formal: the riscv-formal checks as well, about
# an hour with JOBS=4. All write results/formal/.
props:
	bash scripts/props.sh --save
	bash scripts/props.sh --mutants --save

muldiv:
	bash scripts/muldiv_eq.sh --save

formal: props muldiv
	bash scripts/rvfi.sh --save

# Synthesis of both configurations through LibreLane, a sanity check. Under a minute. Writes
# results/synth/.
synth:
	bash scripts/synth.sh --save

# The reported layout of FULL (docs/physical.md): RTL to GDS with every signoff check, the netlist
# against the RTL by proof and by simulation, the power of CoreMark. About three hours. Writes
# results/full/final/.
gds:
	bash scripts/layouts.sh final

# Every other layout that a number in docs/physical.md, docs/predictor.md or results/full/ rests on: the noise clusters
# and the sweeps in flow/full/runs.txt, and the checks of the complete layout with a target buffer. Finished ones are not repeated. More than a hundred runs of 30 to 90
# minutes each, so days on one machine; .github/workflows/batch.yml builds the same files on hosted
# runners. Writes the comparisons, results/full/runs.tsv, and how much the target buffer brings with the clock counted in.
layouts:
	bash scripts/layouts.sh run
	bash scripts/layouts.sh report
	bash scripts/layouts.sh predictor
	bash scripts/predictor.sh speed --save

# Tiny Tapeout's own build steps on the unmodified project template (docs/tiny.md), about ten
# minutes. Writes results/tiny/template.txt.
tt-template:
	bash scripts/tt.sh --save

# TINY: the Tiny Tapeout project written from this repository, through the same steps, then the
# checks the shuttle does not make and the netlist against the RTL (docs/tiny.md). More than an hour.
tt-rv32e:
	bash scripts/tt_rv32e.sh --save

# The FPGA system (fpga/README.md): lint, and its self-test program under Verilator, also with the reset
# button pressed in the middle. Under a minute, without Vivado.
fpga-sim:
	bash scripts/fpga.sh selftest

# FreeRTOS on the unchanged core (docs/freertos.md). The quick one is a single run of the kernel test in lockstep
# with Spike. The full one quotes results/formal/props_mutants.txt and writes results/freertos/.
freertos-quick:
	bash scripts/freertos.sh quick

freertos:
	bash scripts/freertos.sh all --save

# The caches and the AXI4 port around the unchanged core (docs/cache.md). The quick one is under two minutes: lint,
# random traffic on the caches alone, random and directed programs in lockstep with Spike.
cache-quick:
	bash scripts/cache.sh quick

cache:
	bash scripts/cache.sh lint
	bash scripts/cache.sh unit
	bash scripts/cache.sh programs
	bash scripts/cache.sh random
	bash scripts/cache.sh pace
	bash scripts/cache.sh params
	bash scripts/cache_props.sh --save
	bash scripts/cache_props.sh --mutants --save

# Seeded faults in the caches against each layer of their tests on its own, about an hour. Writes results/cache/faults.txt.
cache-faults:
	bash scripts/cache_faults.sh --wide --save

# CoreMark, Dhrystone and small programs against slow memory with and without the caches, and with other shapes of
# them. About ten minutes. Writes results/cache/.
cache-bench:
	bash scripts/cache.sh speed --save
	bash scripts/cache.sh sweep --save

# Everything under results/fpga/: seeded faults, the clock sweeps, the final builds with the simulation of the
# routed netlist, and CoreMark on the same memory image. Needs Vivado (fpga/README.md) and about ten hours, half of
# them for that simulation. Also the 15 builds for the target buffer (results/predictor/arty*.txt), which take about five hours more.
fpga:
	bash scripts/fpga.sh all --save
	bash scripts/predictor.sh speed --save

# The longer random run with fixed seeds.
random:
	bash scripts/sim.sh random --seeds 1:201

# Compiled C in lockstep with Spike (CoreMark, Dhrystone, small programs from riscv-tests), about
# two minutes; and the two scores on FULL, with the split of their cycles, checked against the cost
# table of docs/spec.md section 5.14 at every instruction. Writes results/bench/.
compiled:
	bash scripts/bench.sh lockstep

# All simulation suites one after the other, with one summary in results/sim/. About half an hour.
regression:
	bash scripts/regression.sh --save

bench:
	bash scripts/bench.sh score --save
	bash scripts/cpi.sh --save
	bash scripts/bench.sh mulstep --save

# The branch target buffer (docs/predictor.md): the choice of its size, the cycles of every program with every
# size, the proof that the core without it is the core from before, and its programs behind the caches.
# Writes results/predictor/, but for the layouts (make layouts) and the FPGA builds, which need Vivado.
predictor:
	bash scripts/predictor.sh choice --save
	bash scripts/predictor.sh cycles --save
	bash scripts/bench.sh score --btb --save
	bash scripts/btb_off.sh --save
	bash scripts/cache.sh predictor --save
	bash scripts/cache.sh random --btb 16 --seeds 1:21

# Code and functional coverage of the directed, random and riscv-tests runs on all three
# configurations and on FULL with the target buffer; every hole needs an explanation (docs/coverage.md). About a quarter of an hour.
# Writes results/coverage/.
coverage:
	bash scripts/coverage.sh --save

# Seeded faults against each layer on its own (docs/verification.md section 6). About 40 hours one after the other, most of it
# riscv-formal on the faults of the predictor; scripts/faults.sh --only FAULT --part FILE runs one, and --join puts them together.
# Writes results/faults.txt.
faults:
	bash scripts/faults.sh --save

# The hosted runner has no sources of riscv-tests, so the TINY system runs its firmware there only.
ci: SYSTEM_ARGS = --firmware-only
ci: lint unit sim system fpga-sim freertos-quick cache-quick

quick: env selftest ci paths rvtests props

test: env selftest limits formal-smoke paths regression fpga-sim coverage formal freertos cache predictor synth

reproduce: env selftest formal-smoke paths regression formal freertos synth bench cache cache-bench cache-faults predictor coverage faults tt-template tt-rv32e gds layouts
	@echo "reproduce: every file under results/ regenerated, except results/fpga/, results/cache/fpga.txt and results/predictor/arty*.txt, which need Vivado"
