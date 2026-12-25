# Top-level entry points. Run inside Linux (WSL2 Ubuntu 24.04 on the development machine).
#
#   make setup       rebuild the tool environment from scripts/versions.env
#   make env         print tool versions and compare them with the pins
#   make test        run every test that exists at the current milestone
#   make quick       the part of `make test` that finishes in a few minutes
#   make reproduce   regenerate every number under results/
#
# The project is at milestone M0 (specification under review). There is no RTL yet, so
# `test` and `reproduce` cover only what exists: the tool environment and the tool self-test.
# Each milestone adds its tests to `test` and its numbers to `reproduce`; nothing is ever
# removed from them.

SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

.PHONY: help setup env selftest formal-smoke test quick reproduce

help:
	@sed -n '3,7p' Makefile | sed 's/^# //'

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

# riscv-formal's own reference core through the pinned formal tools (several minutes).
# Writes results/env/riscv_formal_smoke.txt.
formal-smoke:
	bash scripts/selftest/riscv_formal_smoke.sh

quick: env selftest

test: env selftest formal-smoke

reproduce: env selftest formal-smoke
	@echo "reproduce: results/env/ regenerated (the only recorded results at M0)"
