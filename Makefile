# Top-level entry points. Run inside Linux (WSL2 Ubuntu 24.04 on the development machine).
#
#   make setup       rebuild the tool environment from scripts/versions.env
#   make env         print tool versions and compare them with the pins
#   make test        run every test that exists at the current milestone
#   make quick       the part of `make test` that finishes in a few minutes
#   make reproduce   regenerate every number under results/
#
# The project is at milestone M0 (specification under review). There is no RTL yet, so
# `test` and `reproduce` cover only what exists: the tool environment. Each milestone adds
# its tests to `test` and its numbers to `reproduce`; nothing is ever removed from them.

SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

.PHONY: help setup env test quick reproduce

help:
	@sed -n '3,7p' Makefile | sed 's/^# //'

setup:
	bash scripts/setup.sh

env:
	bash scripts/check_env.sh

quick: env

test: env

reproduce:
	bash scripts/check_env.sh
	@echo "reproduce: results/env/tool_versions.txt regenerated (the only recorded result at M0)"
