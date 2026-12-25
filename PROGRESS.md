# Progress

This file is the hand-over note. A new session should be able to continue from it without
reading the conversation that produced the work so far.

## PAUSED by the owner on 2026-12-25, about 16:40 local time

Work stops here until the owner says to resume. Nothing below may be started before that.

State at the pause:

- Committed: spec draft rev 0.1, setup scripts, tool self-test (17 of 17 steps passing).
- Three background jobs were still running when the pause began and were left to finish on
  their own, because stopping them would only waste what they had done:
  1. `scripts/setup.sh pdk`: the IHP PDK download (the sky130 PDK is already installed).
     If it did not finish, rerun `bash scripts/setup.sh pdk`.
  2. `scripts/selftest/riscv_formal_smoke.sh`: 62 of 96 upstream reference checks had passed,
     none failed. It writes `results/env/riscv_formal_smoke.txt` (not committed yet).
  3. The independent spec review: all eight reviewers had reported (86 findings in total,
     unfiltered) and three of the eight second-pass checks were done. Results are in the
     session's workflow journal (run `wf_c8eb9809-4b4`). None of it is in the spec yet.

To resume, in this order:

1. Confirm the three jobs above finished; rerun any that did not.
2. Run `bash scripts/check_env.sh` (never run so far) and commit its output with the
   formal smoke result.
3. Restructure `scripts/setup.sh` so that the whole file is parsed before anything runs
   (wrap the body in `main`), and set `NIX_BUILD_SHELL` in its `in_librelane` helper as
   `scripts/with-librelane.sh` already does. This was held back because bash reads a script
   while running it and the file must not change under a running stage.
4. Fold the verified review findings and the list "Corrections to fold into the spec" below
   into `docs/spec.md`, bump it to rev 0.2 with a changelog entry, commit.
5. Give the owner the shuttle report and stop for the spec review and the TINY sizing
   decision (both are required stops in the brief).

## Where the work stands

| Milestone | State | Evidence |
|---|---|---|
| M0 Specification | Draft rev 0.1 written and reviewed by eight independent reviewers; findings not folded in yet. After that: **owner's review.** No RTL may be written before approval. | `docs/spec.md` |
| M0 Tool environment | Installed from `scripts/setup.sh`: apt, nix, librelane (its own smoke test passed), sky130 PDK, verilator, iverilog, osscad, gcc, spike, sail, sources, venv, act. IHP PDK download in progress at the pause. `scripts/selftest/run.sh` passes 17 of 17. `scripts/check_env.sh` not run yet. | `results/env/selftest.txt`, stamps in `~/tools/rvp/.stamps` |
| M1 Base ISA | not started | |
| M2 M extension | not started | |
| M3 Traps | not started | |
| M4 Formal | not started | |
| M5 Coverage | not started | |
| M6 FULL GDS | not started | |
| M7 TINY GDS | not started; blocked on the sizing decision below | |
| M8 Write-up | not started | |

## Decisions waiting for the owner

1. Approval of `docs/spec.md`. Section 14 of the spec lists the choices most worth a second
   opinion.
2. Tiny Tapeout: whether TINY targets the open shuttle (TTIHP27a, IHP SG13CMOS5L, deadline
   2027-03-08 20:00 UTC, EUR 80 per tile), a later one, or none; and the tile budget to design
   for. The facts are in spec section 10.1; nothing is bought or submitted by the assistant.
3. Whether the repository goes to GitHub, and whether public or private.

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

## How to resume

1. Read `docs/spec.md` (the contract) and this file.
2. `bash scripts/check_env.sh` inside WSL to confirm the tools are still there.
3. Continue with the first milestone above that is not done. Each milestone's exit criteria
   are in spec section 12.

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
  primary sources, each report re-checked by a second pass. Wrote `scripts/setup.sh` with
  pinned versions and started running it. Wrote `docs/spec.md` rev 0.1 and sent it for
  independent review. Wrote a tool self-test (`scripts/selftest/`); its first runs showed
  that the Yosys Verilog front end rejects `import` and `return`, so the RTL will name
  package items with explicit scope and assign function results to the function name.
  Checkpoint commit made while installs and review were still running.

## Corrections to fold into the spec after the review returns

These come from the second-pass checks of the research and from the self-test. They are not
in `docs/spec.md` yet.

1. Section 7: no `import`, no `return` in functions (self-test result above).
2. Section 5.3: cap the total number of outstanding fetch requests, including ones marked
   for discard, at `FETCH_DEPTH`, so that section 4.3's statement holds after redirects.
3. Section 5.12: after an interrupt carrier is cancelled in WB, the refetched instruction is
   exempt from marking, so a glitching interrupt line cannot stall the program.
4. Section 8.4: riscv-formal's `csrw` check can pass for CSRs with fixed bits if RVFI reports
   the value before legalisation; say so, and keep the project's masked checks.
5. Section 9.1: the flow's instance count and area metrics include fill, tap and decap cells,
   and its Fmax metric is register-to-register only. Report cell count without those cells.
6. Section 9.2: wrong as written. On the IHP PDK the flow does fail on a setup violation at
   any of its three corners. What it does not gate on is antenna violations, and Tiny
   Tapeout's precheck runs neither LVS nor an antenna check for IHP.
7. Section 10: 12 tiles plus a demo board is EUR 1,275 (EUR 1,075 with the subsidised
   board). A comparable multicycle RV32E system on this shuttle fits 4x2 tiles at 60%
   utilisation with 989 flops; designs on this process route at 65 to 74%. The process has
   three signal routing layers. Area ratio IHP to sky130 is 1.7 to 1.8.
8. Section 8.1: upstream Spike's `take_interrupt` is private; interrupts are injected by a
   backdoor write to `mip` followed by a step.
