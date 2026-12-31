# Progress

This file is the hand-over note. Whoever continues the work should find here what they need.

## Where the work stands

| Milestone | State | Evidence |
|---|---|---|
| M0 Specification | **Done.** `docs/spec.md` rev 1.0, approved by the owner on 2026-12-25 without changes. Rev 0.1 and 0.2 were reviewed independently (93 and 56 findings). The rev 0.3 edits were not reviewed again; the RTL reviews cover them. | `docs/spec.md`, `docs/review/` |
| M0 Tool environment | Done. Everything installed from `scripts/setup.sh` at pinned versions; `make test` passes (environment check, tool self-test 30 of 30, riscv-formal reference core 96 of 96). | `results/env/` |
| M1 Base ISA | **Done.** Every exit criterion of spec section 12 is met; the independent RTL review found no blocker (19 findings, all closed). | `docs/verification.md`, `docs/formal.md`, `docs/tiny.md`, `docs/review/`, `results/` |
| M2 M extension | **Done.** Lint, unit, directed, `rv32um`, ACT4 `M` and `Zmmul`, 200 random programs, properties, the 8-bit equivalence proof and all 176 riscv-formal checks pass on the same RTL; the independent review found no blocker (3 minor findings). | the same |
| M3 Traps | **Done.** CSRs, traps, interrupts, timer and `rvp_full_top`. Every exit criterion is met; three independent reviewers found no fault in the RTL (5 minor findings, all in the text of the specification, all closed). | the same |
| M4 Formal | **Done.** On the final RTL all 191 riscv-formal checks pass at depths calibrated by cover runs; the project's properties are proven by induction in all three configurations, among them riscv-formal's instruction models on every record of an instruction they cover and a bound on the cycles without a commit; all 65 faults seeded for them (55 in the core and its macro, 10 in the bridge) are found, each by a statement of the group it is meant for. `docs/formal.md` says for every statement whether it is proven or bounded. | `docs/formal.md`, `results/formal/` |
| M5 Coverage | **Done.** On the final RTL: 200 random seeds pass, coverage has no unexplained hole, CoreMark (2.37 per MHz with `-O2`) and Dhrystone are valid, and each of the 19 seeded faults is found by the directed tests, by the random programs and by the project's properties; riscv-formal finds 11 of them, and `docs/verification.md` says why not the others. | `docs/coverage.md`, `docs/verification.md`, `results/coverage/`, `results/faults.txt` |
| M6 FULL GDS | **Done, except for one exit criterion.** Spec section 12 asks for at least three counted timing changes; two meet the rule of section 9.1. The reported layout is on the final RTL, asked for 16 ns, and clean at nine corners: no DRC, LVS, antenna, setup, hold, slew or capacitance violation. The slowest path needs 15.82 ns; five equivalent layouts need 15.81 to 16.28 ns, so there is no margin. The netlist is proven equivalent to the RTL and simulated, CoreMark included. Seven timing changes were made and measured with clusters at three clocks. Two meet the rule in full (M and I: separate ranges at 17 ns and a slowest path with fewer cells). F has separate ranges at 17 ns but no shorter path after routing, so it does not count. | `docs/physical.md`, `results/full/` |
| M7 TINY GDS | **Done.** With the final RTL and two fetch entries on 6x2 tiles the layout passes every build step of the shuttle and the project's stricter signoff at 25 MHz; RTL, netlist and netlist with the delays of wires and cells have the same outputs in every cycle of the firmware test. An independent review of the bridge found one major gap; it is fixed (`docs/bugs.md`, entry 12), and the results are recorded again on the new RTL (the comparison layouts of FULL, which does not contain the bridge, keep the older id). Nothing was submitted. | `docs/tiny.md`, `docs/bridge.md`, `results/tiny/` |
| After the end: the FPGA system | **Built and simulated, not run on a board** (there is none yet). 107.5 MHz on the Arty A7-35T; self-test, 13 seeded faults, CoreMark over the serial line, and the routed netlist with its delays. Next with a board: "On a board" in `fpga/README.md`. | `fpga/README.md`, `results/fpga/` |
| After the end: FreeRTOS | **Done, in simulation.** V11.3.3 with its official port on the unchanged `rvp_full_top`: a kernel test of the project and 24 standard test modules in lockstep with Spike, 33 seeded faults, and the kernel test on the FPGA system at 107.5 MHz. | `docs/freertos.md`, `results/freertos/` |
| After the end: caches | **Done, in simulation and as an FPGA build out of context.** Two caches and one AXI4 port around the unchanged core, proven by induction in four small shapes, 100 seeded faults in simulation and 27 in the proofs, CoreMark 7.4 times faster than without them when memory is 20 cycles away, 102.5 MHz on the Artix-7 (timing analysis). Not part of a layout or of the FPGA system. | `docs/cache.md`, `results/cache/` |
| After the end: branch prediction | **Done, in simulation, with layouts and FPGA builds for clock and area.** An optional branch target buffer (`BTB_ENTRIES`, off by default). With 16 entries CoreMark at `-O2` needs 12 % fewer cycles, 2.71 per MHz. The median clock of eight layouts is 3.7 % lower and the cells take 12 % more area, so CoreMark per second gains 10 % and Dhrystone loses 2 to 3 %. One complete layout is clean at 62.5 MHz. With the option off the core is proven to have the function of the one from before, so the older results still count. All proofs, and the simulations, coverage and seeded faults of the core, were recorded again; FreeRTOS, the FPGA system and the simulated faults of the caches were not. The result files therefore hold more than rows M4 and M5 say: 260 riscv-formal checks in four configurations instead of 191 in three, and 26 more seeded faults (91 for the properties, 45 for each layer on its own). | `docs/predictor.md`, `results/predictor/` |
| M8 Write-up | **Done.** README, this file, and the documents under `docs/`, with their numbers taken from the result files and checked by a separate reader. The three resume bullets were handed to the owner. | `README.md`, `docs/interview.md` |

**The project is finished (2026-12-27): every milestone of spec section 12 is done, with one exit criterion of M6 not met as it is worded** (two
counted timing changes instead of three). The rule was not relaxed for it. What is left waits for the owner: a
submission of TINY to the shuttle, which costs money and needs an account, and a board on which the FPGA system can run. The README lists under "Limitations" what the
project does not claim.

## Decisions taken by the owner (2026-12-25)

- Spec rev 1.0 approved, all sixteen choices of section 14 included.
- TINY targets TTIHP27a (IHP SG13CMOS5L, deadline 2027-03-08 20:00 UTC) at 12 tiles, 6x2
  first. No UART transmitter for now. Nothing is bought or submitted without the owner.
- The repository is public, under the Apache License 2.0.
- Work goes on through the milestones without waiting for approval. Where a choice comes up,
  the recommended option is taken and recorded in the table below. Only three things wait for
  the owner: anything that costs money, needs a new account, or submits to a shuttle.

## Choices made without asking

| Date | Choice | Reason |
|---|---|---|
| 2026-12-25 | No hardware UART transmitter in TINY | Optional; area is the open question, and a UART can be bit-banged on the GPIO |
| 2026-12-25 | Apache-2.0 instead of MIT | Tiny Tapeout requires an Apache-2.0-compatible licence, and it carries a patent grant |
| 2026-12-25 | TINY architecture tests from ACT4 group E through a project driver instead of the frozen ACT3 suite | Current tests instead of deprecated ones; only the framework's selection step is replaced |
| 2026-12-25 | Hazard rows count per test and memory class (zero-wait, with wait states), not per run | A single random run need not hit every row; the rule is written down in `docs/verification.md` 5.1 |
| 2026-12-25 | CI builds the pinned simulators from source with the project's own setup script and caches them | The distribution's packages are older versions; one recipe serves both machines |
| 2026-12-26 | Tiny Tapeout's build steps run with LibreLane 3.1.0 from its Nix flake instead of the action's container image | No container runtime on this machine, and installing one was not needed |
| 2026-12-26 | The equivalence proof of the multiply/divide unit compares with a sum of digit products, and that sum with `*` by enumeration | A direct proof against `*` took over ten minutes per case; both parts are exact |
| 2026-12-26 | The privileged architecture is declared as version 1.13 | The core meets 1.12 and 1.13 alike (spec section 2 says why); 1.13 is the current one |
| 2026-12-26 | Five architecture tests, two of `rv32mi` and two directed tests run without the comparison with Spike | They touch CSRs where the specification and Spike differ by design (`docs/verification.md`, "Tests without Spike"); the tests check themselves |
| 2026-12-26 | Seeded interrupt faults are searched for with one-cycle memories only | The first interrupt is possible in cycle 16; the free memories made the search take hours. A counterexample found this way is valid all the same |
| 2026-12-26 | Two checks that the plan did not have: riscv-formal's instruction models proven without a bound (group `sem`), and a structural list of the paths from inputs to outputs | The first removes the depth limit from 45 bounded checks; the second is the only direct evidence for spec section 4.6 |
| 2026-12-26 | Functional coverage bins are counted in C++ from the trace port and the hazard flags | Verilator has no covergroups; the bins see only what the testbench sees |
| 2026-12-26 | Compiled programs run with the RAM set to zero in both models | Padding bytes of a C structure are copied before they are written; with random contents the two memories would differ for a reason outside the core |
| 2026-12-26 | The baseline for physical design is tagged before the first post-route report is read | Otherwise the first timing-driven change would already be in it |
| 2026-12-26 | A check that the plan did not have: a proof that the core never stops (group `live`) | `liveness` and `hang` of riscv-formal look at a bounded depth only |
| 2026-12-26 | The flash and RAM models for TINY were written by a separate reader of the data sheets, who saw neither the bridge nor its description | A model by the designer of the bridge repeats the misunderstandings of its designer |
| 2026-12-26 | The formal properties and equivalence proofs run in `make test` but not in CI | The hosted runner has only the simulators; the results are in `results/formal/` with the id of the RTL they belong to |
| 2026-12-26 | The wire capacitance the flow estimates with is fitted from an extracted layout, for both PDKs, instead of taken from the LEF | The LEF's values are half of the extracted ones, so the repair steps saw no slew violation where the finished layout had thousands (`scripts/wire_rc.py`) |
| 2026-12-26 | Independent long jobs (comparison layouts, seeded faults, riscv-formal) also run on the hosted runners of this public repository, by a workflow that is started by hand | One layout takes 40 to 90 minutes and a comparison needs fifteen; the same scripts with the same pinned tools run there, free of charge. One layout is built in both places to see that the result is the same |
| 2026-12-26 | The routed netlist is proven against the RTL with a script of the project (`scripts/equiv.sh`) | The step of the flow is experimental and has no script for this design. With the registers matched by name the proof takes half a minute, so it can also be tried on netlists with seeded faults |
| 2026-12-26 | The gate-level comparison is made twice: with numbers everywhere in the environment, where every pin has to agree in every cycle, and with unknown values, where three data-port outputs may be unknown in the netlist while there is no request | The first run on the final netlist failed the one comparison there was in 24 programs. The cause is how a four-state simulator treats an unknown word in RTL and in gates, not the netlist, which is also proven equivalent (spec section 6) |
| 2026-12-26 | Versions of the RTL are compared at 17 ns, without setup buffering and with five layouts each, and again at 16 ns with the settings of the reported layout | At 20 ns the flow stops as soon as the clock is met, so later changes cannot be told apart, and buffer chains that the repair puts into a hopeless path make the baseline look worse than it is |
| 2026-12-26 | The reported layout uses two timing steps of LibreLane that are off by default (`flow/full/timing.json`) | One layout each at 18 ns: repair after global routing brought 1.7 ns, with timing-driven placement 1.9 ns; the slew violations that came with it are gone with a second slew repair behind it |
| 2026-12-26 | The bridge is changed after the final layout: its start-up ends five modes of the flash instead of one (`docs/bugs.md`, entry 12) | The gap was first documented as a limitation, because a change makes every recorded result belong to an older RTL. But specification section 8.6 says that confirmed findings are fixed, and wrong words executed without an error are the worst kind. Everything was recorded again |
| 2026-12-26 | The recorded TINY layout was built on a hosted runner, by the project's script and with the tools it pins, and not by the shuttle's action | The same script ran here for the earlier layouts; this machine was busy, and the runner has the same versions |
| 2026-12-26 | The run of the TINY netlist with delays counts only if every delay in the file finds its place, and TINY's signoff also judges recovery, removal, fanout, constraints and parasitics | The first version left out the delays of the wires without failing (`docs/bugs.md`, entry 11), and specification section 9.2 asks for the same conditions as for FULL |
| 2026-12-26 | Place and route of TINY aims at seven loads on a net, while the signoff keeps the limit of eight | The antenna step adds a diode after the last repair, and two nets of one layout ended with nine loads; changing the limit of the check instead would have been a waiver |
| 2026-12-27 | TINY's flow repairs with more margin for hold and slew than the template (`flow/tiny/src/config.json`) | Two layouts missed hold and slew by little (`docs/tiny.md`, section 4). Candidates with different margins were built side by side to save time; which one is taken was fixed before they had finished: the first clean one in the order of the smallest margin |
| 2026-12-26 | The GDS of the reported FULL layout is in the repository, compressed, with its checksum | 7 MB, and the result of the project |
| 2026-12-27 | One ceiling of 60 % of the memory for all jobs of the project together, off on hosted runners (`scripts/limit.sh`) | A limit per process does not bound several solvers side by side, and a limit on address space does not suit the layout tools. A hosted runner is used once and by nobody else |
| 2026-12-27 | The rule for a timing change that counts stays as it is, although change F then fails it and M6 has two counted changes instead of three | F has separate ranges and one level less after synthesis, but the rule asks for a shorter path in the timing report. Changing the rule after the results are known would be a waiver |
| 2026-12-27 | A seeded fault meant for a property group of the core counts only if a statement of that group finds it (`not_own` in `scripts/props.py`) | Before, an assertion in the RTL was enough, and the table did not show that every group can fail (`docs/bugs.md`, entry 16) |
| 2026-12-27 | The clocks of every serial frame and the word of each read answer are proven for the bridge, instead of taking the claim out of the documents | The documents had said it without a property behind it. The proof takes seconds, and three new seeded faults show that it can fail |
| 2026-12-27 | The random part of the parameter sweep is 20 seeds on each of the six configurations | The specification asks for a short run and gives no number; the main configurations have 200 |
| 2026-12-26 | The last of seven timing changes is kept although its gain is not separated from the scatter | At 16 ns three of its five layouts are free of any violation, one of the version before, and it has less area; `results/full/improvements.md` reports the comparison as not shown |
| 2026-12-27 | FPGA: the macro of the chip as it is, in a system of block RAM, serial transmitter and LEDs, for the Arty A7-35T first | There is no board yet. The Arty is the smaller of the two usual ones, and what fits there also fits the Nexys A7-100T; both are built |
| 2026-12-27 | Vivado is called from the script and is not part of `scripts/setup.sh` or of CI | It is not open source, takes tens of gigabytes, and was already installed here; the self-test in simulation needs only the open tools and runs in CI |
| 2026-12-27 | The clock sweep has one layout for each clock | Vivado gives the same layout for the same input, so there is no scatter to measure without changing something; the table shows ten clocks side by side instead |
| 2026-12-28 | The routed netlist is simulated with explicit elements for wires into bus pins and for carry chains | Vivado's simulator reads these delays and uses others or none, and it checks one bit of a bus only (`docs/bugs.md`, entry 19). Leaving out its messages would have been a waiver |
| 2026-12-28 | FreeRTOS: the kernel, the port and the standard test tasks are fetched at pinned commits and never changed; faults go into copies | Then "runs FreeRTOS" means the original. A changed kernel would test itself |
| 2026-12-28 | Three rounds of 3,000 ticks for the standard test tasks, and a longer tick with wait states | Measured: the slowest module needs up to 24 million cycles for its first pass, and some show an error only one or two questions later. With less time modules report no progress although nothing is wrong |
| 2026-12-28 | The caches keep code and data consistent by themselves, with two messages between them, and `rtl/` stays as it is | The core has no output that says FENCE.I. A new output would have made every recorded result belong to an older RTL |
| 2026-12-28 | A line that was cleaned stays dirty until memory has confirmed it; a victim that memory refuses is lost, and only `wb_err_o` says so | The first keeps the core from running old code (`docs/bugs.md`, entry 20). For the second the line would need a place to wait in, for a case in which memory is broken anyway |
| 2026-12-28 | The caches are proven in shapes with two sets and lines of two and four words, and simulated in six shapes up to the default one and beyond | The proofs of all four shapes take six minutes. Sets do not interact in the rules, but that is an argument and not a proof, so the document says which shapes are proven |

## What rev 0.2 changed in the design (see spec section 16 for the full list)

- CSR instructions are serialised by holding decode (3 cycles), not by a commit flush.
- The interrupt decision is made once, when the carrier leaves decode; no re-check at commit.
- Outstanding fetch requests are capped at `FETCH_DEPTH` including discarded ones; explicit
  same-cycle redirect rules; a fetch-enable flop keeps the request low in reset.
- The EX redirect is suppressed behind a flush-class instruction; forwarding sources are
  registers only.
- TINY keeps the 64-bit counters and timer (`CNT_WIDTH` removed), which moves its size
  estimate to 12 tiles.

## What rev 0.3 changed (spec section 16 has the full list)

The design is unchanged. Three reviewers modelled the control rules cycle by cycle and ran
random programs through the models without finding an architectural error. What changed:

- Normative corrections: the interrupt latency table and its precondition; rule P8 (slaves
  are reset with the core); the over-fetch bounds; the cycle costs are stated for
  `FETCH_DEPTH` = 3, with the other depths given; a software rule that start-up code writes
  `x1` to `x31` before the first load or store; several ambiguities removed.
- Formal plan: riscv-formal's `csrc_inc`, `csrc_zero` and `csrc_const` are replaced by
  project-owned properties (the first fails on a correct core with writable counters, the
  second cannot fail with legalised trace values, the third lacks trace groups).
- Milestones: FENCE.I moves to M1; M1 and M2 simulate `rvp_core`, `rvp_full_top` enters in M3;
  TINY runs with `FETCH_DEPTH` 1 and 2 from M1; the unmodified Tiny Tapeout template is tried
  locally in M1 if TINY targets the open shuttle.

## Things learned that are not obvious from the repository

- A result file names the RTL it belongs to by the git tree id of `rtl/`
  (`scripts/provenance.py`); `git rev-parse --short=12 COMMIT:rtl` has to print the same.
- A solver that has to see that two multipliers of different structure agree needs minutes at
  8 bits. Writing the reference with the same structure and comparing it with `*` by enumeration
  is ten times faster. ABC's `pdr` closes the cases that induction does not.
- An assertion that compares a signal with the flag that gates it cannot fail. Seeded faults
  have to hit the flag as well (`docs/bugs.md`, entry 5).

- Yosys turns a case table into a ROM, and in the induction step the contents of a ROM are
  arbitrary. A proof then fails with a decoder that decodes nonsense. `memory_map -rom-only`
  after `prep` turns the table back into logic.
- An induction that fails in a state that looks impossible usually needs one more invariant, not a
  larger k. The trace of the induction step (`trace_induct.vcd`) shows which register to tie down.
- In LibreLane's pin order file every line that starts with `#` is a side (`#N`, `#WR`); there are
  no comments.

- Assertions and parameter checks, measured by the self-test: the only assertion form every
  tool accepts is an immediate `assert` or `cover` in a block clocked by `clk_i` and enabled
  by `rst_ni`. `bind` works in Verilator only. `assert ... else $error`, `assert property`
  and assertions inside an asynchronous-reset block are each rejected by one tool or another.
  Verilator needs `-Werror-USERERROR`, or it builds past an elaboration-time `$error` when
  `-Wno-fatal` is set. Icarus prints a failed assertion and exits 0, so its log is searched.
- A shell heredoc inside a heredoc ends the outer one early and the rest runs as commands.
  Scripts that contain heredocs are edited from a script file, not from an inline heredoc.
- Linking and stepping upstream Spike as a library works on this machine
  (`scripts/selftest/spike_step.cc`): Spike keeps RV32 values sign-extended in 64 bits, so
  comparisons use the low 32 bits; a commit-log file handle must be given before logging is
  enabled.

- The Yosys Verilog front end (0.72) rejects `import` in every position and `return` in
  functions; Verilator and Icarus accept both. The RTL names package items with explicit
  scope and assigns function results to the function name. `unique`/`priority` are not used.
  `scripts/selftest/sv_subset.sv` is the executable record of the allowed subset.
- A tool that runs away can take the whole virtual machine down: Icarus with `MUL_STEP=-1` and Verilator on a memory of 16 million elements that is
  only accessed at constant indices each used more than 10 GB, and every session on the machine ended, also those of other users of it. A limit
  per process is not enough when several solvers run side by side. `scripts/env.sh` puts all jobs of the project under one ceiling
  (`scripts/limit.sh`); put `. scripts/limit.sh` in front of a command that is typed by hand, too. A killed run has exit status 137 or 143 and
  counts as not run, never as a pass, a fail, or a fault that was found.
- A Windows `.bat` file takes `=`, `,` and `;` on its command line for spaces. Options of Vivado's tools that contain one go into a file (`-f`, `-file`).
- "SDF backannotation was successful" of Vivado's simulator means that the file was read, not that a delay is used. `docs/bugs.md`, entry 19, says what is missing.
- With `-debug typical` a snapshot of that simulator can be probed from Tcl; cells marked `celldefine` stay hidden, unless the vendor's model is compiled into a library that is searched first.
- A laptop that sleeps keeps the jobs but not the time. Long runs need the charger and the lid open.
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
- Every version except that of Vivado (2025.2.1, `fpga/README.md`) is pinned in `scripts/versions.env`. `scripts/setup.sh` installs everything else;
  `scripts/check_env.sh` prints what is installed and compares it with the pins.
- Three tool sets are kept apart on purpose (`scripts/env.sh` explains why):
  simulation and software on the normal PATH; formal through `scripts/with-formal.sh`;
  place and route through `scripts/with-librelane.sh`.
- Installing Nix (needed by LibreLane) changed the WSL distro outside this project: `/nix`,
  `/etc/nix/nix.conf`, a `nix-daemon` systemd service and build users. To remove it:
  `/nix/nix-installer uninstall`.
- The Tiny Tapeout action uses LibreLane 3.1.0, everything else here 3.1.1. Both are installed;
  the shuttle's version and PDK commit have to be read again before a submission (`scripts/versions.env`).

## How to resume

1. Read `docs/spec.md` (the contract) and this file.
2. `make env` inside WSL to confirm the tools are still there.
3. Every milestone is done, except for the criterion of M6 named above. Ideas for more are in `docs/interview.md`, questions 19 and 20, and in `results/full/improvements.md`
   ("Changes that were not made"). A change to `rtl/` makes every result file that names the old tree id out of date.
4. `make test` takes a few hours. `make reproduce` also builds every comparison layout and takes days on one machine;
   the workflow `batch.yml` spreads the layouts over hosted runners. `make fpga` makes `results/fpga/` and `results/predictor/arty*.txt` again; it is not part of `make reproduce`, needs Vivado and
   takes about fifteen hours.
5. Results in `results/`, except `results/fpga/` and `results/freertos/`, are made from a clean clone, so that no uncommitted file can be in them:
   `git clone . ~/work/rv32im-rtl2gds/clean`, then the scripts with `--save` and
   `RVP_WORK=~/work/rv32im-rtl2gds/cleanwork`, then the files are copied back.
   The FPGA and FreeRTOS results are made in the working tree. Each file names the git ids of the design, test bench and program sources that it was built from, and these have to be those
   of the commit (`git rev-parse --short=12 COMMIT:fpga/rtl` and so on).

## Working rules (from the project brief)

- Commit after each passing step. Keep this file current.
- One command runs all tests (`make test`), one reproduces every reported number
  (`make reproduce`), except the FPGA builds (`make fpga`)
  and `results/cache/fpga.txt` (`scripts/cache.sh fpga --save`), which need Vivado.
- Never weaken, skip or delete a failing test, and never waive a violation, to get a pass.
  Report it instead.
- Every real bug goes into `docs/bugs.md` with symptom, root cause, fix and the test that
  catches it.
- A bounded formal check is never described as a full proof. State the depth.
- Independent reviewers work from the spec, not from the testbench.
- Stop and ask before anything that costs money, needs an account, or changes files outside
  the project beyond normal package installs. Never submit to a shuttle.

## Log

- 2026-12-25: Checked the machine (no EDA tools in the Linux environment; Vivado was installed on the Windows side). Researched current tool versions,
  install methods, the Tiny Tapeout shuttle and verification and physical-design methods from
  primary sources, each report re-checked by a second pass. Wrote and ran `scripts/setup.sh`
  with pinned versions; wrote the tool self-test and the formal tool check. Wrote
  `docs/spec.md` rev 0.1, had it reviewed independently, and rewrote it as rev 0.2. A second
  review of rev 0.2 (cycle models of the control rules, closure of the first review's
  findings, plan and fact checks) found no blocker; its 56 confirmed findings are folded in
  as rev 0.3. The self-test grew to 30 steps: stepping Spike as a library, the assertion
  form, the parameter check, seeded-fault and cover runs. Stopped for the owner's spec review
  and the TINY sizing decision.
- 2026-12-25: The owner approved the specification (rev 1.0), chose TTIHP27a at 12 tiles and a
  public repository, and asked for the work to go on without approval stops.
- 2026-12-26: M1 finished: RTL, unit tests, testbench with Spike lockstep, directed tests,
  `rv32ui`, architecture tests on FULL and on both TINY depths, random programs, properties by
  induction, riscv-formal, seeded faults, the Tiny Tapeout template, a synthesis run and an
  independent review by four reviewers. Five bugs are in `docs/bugs.md`. Started M2.
- 2026-12-26: M2 finished: the unit, its equivalence proof, the riscv-formal M checks and an
  independent review. No bug in the RTL was found after the unit entered the core. Started M3.
- 2026-12-26: M3 finished: CSR unit, traps, interrupts, timer block, `rvp_full_top`; ACT4 with the
  privileged groups, `rv32mi`, lockstep with interrupts, a CSR reference model proven equal to the
  core by induction, and an independent review by three reviewers. No bug in the RTL was found.
  CoreMark and Dhrystone run in lockstep. Started M4 and M5 side by side.
- 2026-12-26: M4 finished. The instruction models of riscv-formal and the progress bound are proven
  without a depth limit; what stays bounded is listed in `docs/formal.md`. No bug in the RTL was
  found by it. M5, M6 and M7 go on side by side.
- 2026-12-26: M5 finished on the final RTL. M6: a baseline, seven timing changes with five layouts of each version at 17 and at 16 ns,
  sweeps of clock, utilisation and flow settings, and the reported layout with equivalence proof, gate-level runs and power. The
  gate-level comparison of the first run failed for a reason that is not in the design; the choice table and spec section 6 say what was
  changed in it. M7: the bridge, a first layout that failed the stricter signoff, the fitted wire capacitance, a clean one, the review of the bridge, its longer
  start-up, and the final layout. M8.
- 2026-12-27: after the end: one memory ceiling for all jobs (`make limits`), and bug 14 in the campaign of the seeded faults. The RTL and the
  recorded results are unchanged.
- 2026-12-27: a final check of every document against the files, by readers who had written neither. Corrected: a full test that failed on an empty Nix
  cache (bug 15), 12 seeded faults that were credited to the wrong properties (bug 16), a random run of the parameter sweep that had been planned and not
  run, claims about the bridge that no property made (now proven), the count of timing changes that meet the rule (two, not three), and the wording of some thirty
  statements. The RTL and the layouts are unchanged; the simulation and property results are recorded again.
- 2026-12-27: the full `make test` on a hosted runner found two things in the scripts that this machine had not shown: bug 15, and bug 17 in the test of the memory
  ceiling. The expectation of that test was corrected and not only relaxed: it had one check that the kernel does not promise, and has three now that it does.
- 2026-12-27 and 28: the FPGA system. Block RAM, serial transmitter, start-up and self-test around the unchanged macro; clock sweeps in Vivado (place, route and timing analysis) for the parts of two boards, nothing run on a board; review of the system (its
  findings were fixed before the first recorded run; bug 18). The simulation of the routed netlist took the longest: the simulator used wrong delays without a word (bug 19).
- 2026-12-28: instruction and data cache with one AXI4 port. Two independent reviewers found two bugs in the handling of failed write-backs (bugs 20 and 21), and why the
  tests had not (bug 22). The seeded faults of the caches then showed that the protocol checker of all test benches had never looked at the reset of the memories (bug 23). `tb/` changed for that, and
  every test bench that uses the checker ran again.
- 2026-12-28 and 29: a final review of the caches by five readers, then two more rounds against the corrected checks. No bug in the RTL. The proofs could not see four kinds of faults, and a case of one of them after the first correction (bug 24), the simulations missed short addresses, a wrong error
  pin, slow caches and forgetful ones (bug 25), and a test run could use the simulator of another RTL (bug 26). The benches have memory above the first 4 MiB now, resets in the middle of traffic, four more rules for the inside of the caches and an exact
  comparison of cycles. Proofs, seeded faults and speed are recorded again; every cycle count is the same as before.
