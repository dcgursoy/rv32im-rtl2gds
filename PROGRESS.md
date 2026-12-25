# Progress

This file is the hand-over note. A new session should be able to continue from it without
reading the conversation that produced the work so far.

## Where the work stands

| Milestone | State | Evidence |
|---|---|---|
| M0 Specification | `docs/spec.md` rev 0.2: rewritten after an independent review of rev 0.1 (eight reviewers, 86 findings, each checked by a second reviewer). **Waiting for the owner's review.** No RTL may be written before approval. | `docs/spec.md`, `docs/review/spec-rev0.1-findings.tsv` |
| M0 Tool environment | Done. Everything installed from `scripts/setup.sh` at pinned versions; `make test` passes (environment check, tool self-test 17 of 17, riscv-formal reference core 96 of 96). | `results/env/` |
| M1 Base ISA | not started | |
| M2 M extension | not started | |
| M3 Traps | not started | |
| M4 Formal | not started | |
| M5 Coverage | not started | |
| M6 FULL GDS | not started | |
| M7 TINY GDS | not started; needs the sizing decision below | |
| M8 Write-up | not started | |

## Decisions waiting for the owner

1. Approval of `docs/spec.md`. Section 14 lists the sixteen choices most worth a second
   opinion.
2. Tiny Tapeout (spec section 10): whether TINY targets the open shuttle (TTIHP27a, IHP
   SG13CMOS5L, deadline 2027-03-08 20:00 UTC, EUR 80 per tile), a later one, or none; and the
   tile budget. The estimate is 12 tiles (6x2 or 3x4); 8 tiles would mean dropping things the
   privileged specification requires. Nothing is bought or submitted by the assistant.
3. Whether the repository goes to GitHub, and whether public or private. (A Tiny Tapeout
   submission needs a public repository under an Apache-2.0-compatible licence.)

## What rev 0.2 changed in the design (see spec section 16 for the full list)

- CSR instructions are serialised by holding decode (3 cycles), not by a commit flush.
- The interrupt decision is made once, when the carrier leaves decode; no re-check at commit.
- Outstanding fetch requests are capped at `FETCH_DEPTH` including discarded ones; explicit
  same-cycle redirect rules; a fetch-enable flop keeps the request low in reset.
- The EX redirect is suppressed behind a flush-class instruction; forwarding sources are
  registers only.
- TINY keeps the 64-bit counters and timer (`CNT_WIDTH` removed), which moves its size
  estimate to 12 tiles.

## Things learned that are not obvious from the repository

- The Yosys Verilog front end (0.72) rejects `import` in every position and `return` in
  functions; Verilator and Icarus accept both. The RTL names package items with explicit
  scope and assigns function results to the function name. `unique`/`priority` are not used.
  `scripts/selftest/sv_subset.sv` is the executable record of the allowed subset.
- Bash reads a script while running it. `scripts/setup.sh` is wrapped in `main` so that
  editing it during a long stage is harmless; do the same for any long-running script.
- LibreLane's Nix checkout must be a full git clone (a shallow clone fails with "revCount is
  not available").
- `ciel ls` prints only the hash when its output is not a terminal; the installed PDK
  versions are read from the symlinks under `~/.ciel`.
- The WSL distro is shared with other projects of the owner (other tool trees under the
  home directory, other processes). Leave anything not under `~/tools/rvp` or
  `~/work/rv32im-rtl2gds` alone.
- Run WSL commands from the Windows side through a launcher script in a path without spaces;
  the repository path contains a space.
- The detailed review output and the research reports are kept outside the repository in
  `~/work/rv32im-rtl2gds/notes/` (review/lens1.md to lens8.md, research/*.md).

## Environment

- Host: Windows 11 with WSL2 Ubuntu 24.04 (distro name `Ubuntu-24.04`, 8 vCPU, 15 GB).
- The repository is on the Windows side. Tools, third-party sources and all build output are
  on the Linux file system: `~/tools/rvp`, `~/tools/rvp/src`, `~/work/rv32im-rtl2gds`
  (`scripts/paths.sh`).
- Every version is pinned in `scripts/versions.env`. `scripts/setup.sh` installs everything;
  `scripts/check_env.sh` prints what is installed and compares it with the pins.
- Three tool sets are kept apart on purpose (`scripts/env.sh` explains why):
  simulation and software on the normal PATH; formal through `scripts/with-formal.sh`;
  place and route through `scripts/with-librelane.sh`.
- Installing Nix (needed by LibreLane) changed the WSL distro outside this project: `/nix`,
  `/etc/nix/nix.conf`, a `nix-daemon` systemd service and build users. To remove it:
  `/nix/nix-installer uninstall`.
- Still to pin at M1: riscv-tests and riscv-test-env commits. Still to install at M7: the
  LibreLane version of the Tiny Tapeout action (3.1.0 today) next to 3.1.1.

## How to resume

1. Read `docs/spec.md` (the contract) and this file.
2. `make env` inside WSL to confirm the tools are still there.
3. If the spec is approved: start M1 (spec section 12 has scope and exit criteria). The first
   steps of M1 are the Spike library prototype for lockstep stepping (spec 8.1) and the
   applicability table for riscv-tests and the architecture tests (spec 8.2).
4. If the spec is not yet approved: nothing else may start.

## Working rules (from the project brief)

- Commit after each passing step. Keep this file current.
- One command runs all tests (`make test`), one reproduces every reported number
  (`make reproduce`).
- Never weaken, skip or delete a failing test, and never waive a violation, to get a pass.
  Report it instead.
- Every real bug goes into `docs/bugs.md` with symptom, root cause, fix and the test that
  catches it.
- A bounded formal check is never described as a full proof. State the depth.
- Independent reviewers work from the spec, not from the testbench.
- Stop and ask before anything that costs money, needs an account, or changes files outside
  the project beyond normal package installs. Never submit to a shuttle.

## Log

- 2026-12-25: Checked the machine (no EDA tools present). Researched current tool versions,
  install methods, the Tiny Tapeout shuttle and verification and physical-design methods from
  primary sources, each report re-checked by a second pass. Wrote and ran `scripts/setup.sh`
  with pinned versions; wrote the tool self-test and the formal tool check. Wrote
  `docs/spec.md` rev 0.1, had it reviewed independently, and rewrote it as rev 0.2. A second,
  narrower review of the redesigned parts of rev 0.2 was started; its outcome is recorded in
  the spec changelog. Stopped for the owner's spec review and the TINY sizing decision.
