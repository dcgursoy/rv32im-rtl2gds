# Bug log

Every real bug found after a block first passed its own tests is recorded here, newest last.
A bug is "real" if the RTL, the testbench or a flow script did the wrong thing; typos caught
by the compiler or lint before a first run are not logged.

Each entry has the same five parts:

- **Symptom:** what was observed, and where (test name, seed, formal check, flow step).
- **Root cause:** the actual mistake, in terms of the design.
- **Fix:** what changed, with the commit.
- **Caught by:** the test that fails without the fix. If no existing test failed, a test was
  written first and shown failing; it is named here.
- **Why it escaped:** which earlier layer should have caught it and did not.

## 1. Trace port hides the data of a store that gets an error response (2026-12-25, M1)

- **Symptom:** riscv-formal check `bus_dmem_io_write_fault`, FULL, counterexample at depth 15:
  `sb` to `0xFFFFF828` answered with an error. The bus shows the byte `0xFF`, the record
  shows the right address and fault mask but `rvfi_mem_wdata` = 0.
- **Root cause:** `rvp_rvfi` forced `rvfi_mem_wdata` to 0 for every access fault, together with
  the memory masks. Section 4.7 of the specification did not say what the port shows. The
  pipeline itself was right; only the observer was wrong.
- **Fix:** the observer reports the store data in both cases; specification revision 1.3 says so.
- **Caught by:** `bus_dmem_io_write_fault` in all three configurations. The induction property
  `p_bus_wdata` and the testbench scoreboard now compare the data of faulting stores too.
- **Why it escaped:** the scoreboard compared address and lanes of a faulting store and left
  the data out, and Spike has no opinion on a write that did not happen.

## 2. `setup.sh` stamped a failed build as done (2026-12-25, M1)

- **Symptom:** the hosted CI run for `a66ed16` printed "spike: ok in 2 s" although `configure`
  had stopped with "device-tree-compiler not found".
- **Root cause:** each stage ran as the condition of an `if`. Bash switches `set -e` off inside
  a condition, so a stage carried on after a failing command, and its last command decided.
- **Fix:** a stage runs in a subshell with `set -e` of its own, outside any condition, and its
  exit status is taken from there. The Spike stage also checks that the program exists.
- **Caught by:** a stage changed to fail half way: it must exit non-zero and leave no stamp.
- **Why it escaped:** on the development machine every stage had succeeded.

## 3. CI trusted a stamp from another machine (2026-12-25, M1)

- **Symptom:** all Verilator unit tests failed on the hosted runner from the second run on,
  with the same sources that passed in the first.
- **Root cause:** the tool cache holds the stamps of `setup.sh`, among them the one for the
  system packages. A new runner restored the stamp and skipped the installation, so `ccache`,
  which Verilator's makefiles call, was missing.
- **Fix:** the workflow installs the system packages on every run, whatever the stamp says.
- **Caught by:** the workflow itself. `scripts/unit.sh` now prints the end of a failed log, so
  the reason shows in the run.
- **Why it escaped:** the first run built everything and had no cache.

## 4. An illegal `RV32E`, `EXT_M` or `RF_RESET` built a different core (2026-12-26, M1)

- **Symptom:** `rvp_core` with `RV32E` = 2 elaborates without a message in Yosys and Icarus
  Verilog and is an RV32I core with 31 registers. Section 2 of the specification says that an
  illegal value stops elaboration. Found independently by three of the four RTL reviewers.
- **Root cause:** the three parameters were single bits. The value is cut to its low bit when it
  is assigned, so there was nothing left to check, and no check existed.
- **Fix:** in `rvp_core` they are integers with a check each.
- **Caught by:** three new cases in `scripts/lint.sh`, which ask for the module's own message.
- **Why it escaped:** the lint script tried illegal values only for the parameters that had a
  check.

## 5. Two checks that could not fail (2026-12-26, M1)

- **Symptom:** with the redirect-done flag removed from the RTL, a branch held in EX raises its
  redirect again in every cycle and no RTL assertion fires. With the forcing of `x0` to 0 removed
  from the operand path, the trace port still shows 0 for `x0`.
- **Root cause:** `a_redirect_first` compared the redirect with the very flag that masks it. The
  observer `rvp_rvfi` put the 0 for `x0` in by itself instead of passing on what the core used.
- **Fix:** `a_redirect_once` keeps a flag of its own. The observer passes the operand on, so the
  comparisons with `x0` in the lockstep checker, in riscv-formal and in the property group `reg`
  now look at the core.
- **Caught by:** the reviewers' seeded faults, now `redirect_flag` and `x0_operand` in
  `scripts/props.py`.
- **Why it escaped:** the seeded fault for this rule removed the term from the redirect equation,
  which the assertion does see, and not the flag behind the term. No seeded fault touched `x0`.

## 6. The bridge ended a RAM read inside the last byte (2026-12-26, M7)

- **Symptom:** the RAM model reports "CE# rose inside a byte that is being read" for every RAM read.
  The data were right and the programs passed.
- **Root cause:** a quad read needs 28 clocks: 8 for the command, 6 for the address, 6 wait cycles and 8
  for the data. The bridge samples the last four bits at the falling edge before the 28th rising edge,
  gave the response and raised the chip select there, after 27. The data sheet asks for whole bytes
  and for a hold time of the chip select after the last clock.
- **Fix:** the read gives its last clock pulse after the response, in two states of its own
  (`S_LAST`, `S_CLOSE`). The response is as early as before; a transaction right behind a RAM read
  starts two cycles later.
- **Caught by:** the independent RAM model in every program that loads from RAM; now also by the
  assertion `a_ram_clocks` in `tb/bridge_pin_props.sv`, which is proven, and by the seeded fault
  `ram_cut_read`.
- **Why it escaped:** the bridge's first unit test used a memory model written along with the bridge. It
  had the same reading of the data sheet.

Problems found in the specification before any RTL existed are not bugs in this sense. They
are recorded in the changelog at the end of `docs/spec.md`.

## 7. The regression called a passing suite failed (2026-12-26, M6)

- **Symptom:** the first run of `make regression` from start to end: 13 suites passed, `inject` was listed as
  failed with exit status 0.
- **Root cause:** `scripts/regression.py` takes the result lines out of the output of each suite and treats
  a suite without one as failed, so that a script that dies early cannot count as passed. The pattern did
  not know the line of `inject` ("20 corrupted records, 20 reported at the right place"). The suites had
  been run one by one until then.
- **Fix:** the pattern knows the line. A suite still needs the exit status 0 and a result line.
- **Caught by:** the regression itself.

## 8. The layout flow did not see its slew violations (2026-12-26, M6)

- **Symptom:** about 4,000 pins of the finished FULL layout exceeded the slew limit at the slow corner. The
  repair steps of the flow had reported none.
- **Root cause:** until the wires are routed, their capacitance is estimated from the technology LEF, which
  leaves out the coupling between wires. It is half of what the extraction finds. The TINY layout on the
  other process had the same problem with 15 pins.
- **Fix:** both configurations carry values fitted from an extracted layout (`LAYERS_RC`,
  `scripts/wire_rc.py`). The limits are unchanged.
- **Caught by:** the electrical checks after extraction, which the configuration turns into errors.

## 9. The packed layout of a full run had no DRC and LVS results (2026-12-26, M6)

- **Symptom:** the first full run on a hosted runner ended with `CLEAN` there. After download, the same
  run was shown with "no result" for DRC, XOR, LVS and overlaps.
- **Root cause:** `harden.py pack` stored the state of the timing and extraction steps, but not that of the last
  step, and only the last one has the metrics of the physical checks. `show` computes the summary again from what
  is there and overwrote the correct one.
- **Fix:** `pack` stores the state of the last step.
- **Caught by:** `harden.py`, which counts a missing result as a problem and not as zero.

## 10. The gate-level test of TINY stopped now and then (2026-12-26, M7)

- **Symptom:** on a hosted runner the run with the delays of the layout left no record of the outputs,
  and `make tt-rv32e` failed after a clean layout. The log says "cannot create regular file
  '../info.yaml': File exists". The same script had passed before.
- **Root cause:** `scripts/tt_gates.sh` starts three simulations side by side, and each of them copied the
  same file into their common parent directory. If two copies start together, one can fail, and
  `set -e` ends that run before the simulation.
- **Fix:** the script copies the file once, before it starts the runs.
- **Caught by:** the check for a run without a record, which is a failure and not an empty comparison.
- **Why it escaped:** it depends on the timing of the processes, and the copy had always won.

## 11. The netlist of TINY was simulated without the delays of its wires (2026-12-26, M7)

- **Symptom:** none in the result. The run "with the delays of the layout" passed on the earlier layouts. Its log held some
  10,000 lines "SDF ERROR: Could not find net. Did you run iverilog with '-ginterconnect'?", which nothing looked at.
- **Root cause:** Icarus Verilog places the wire delays of an SDF file only if the model was compiled with
  `-ginterconnect`. Without it the simulation has the delays of the cells alone.
- **Fix:** the option is in `flow/tiny/test/Makefile`. `scripts/tt_gates.sh` counts the delays in the file and the errors from
  reading it, and one error is a failure. No result had been recorded with the incomplete delays.
- **Caught by:** reading the log while looking for entry 10.
- **Why it escaped:** the check looked at the outputs only. A simulation with too few delays passes more easily, not less.

## 12. The bridge did not end every mode that another project can leave on in the flash (2026-12-26, M7)

- **Symptom:** the flash can be told (`77h`) that quad reads stay inside a section of 8 to 64 bytes. If another project on the
  same board left that on and only the chip was reset, TINY got the first words of a section again instead of the
  next ones. It executed them, and nothing reported an error.
- **Root cause:** the start-up ended the continuous quad read only. Three other modes (QPI mode, continuous dual read, power-down) were
  listed in `docs/bridge.md` as needing a power cycle, and burst wrap was missing from that list.
- **Fix:** the start-up ends all five, with four more frames and a second wait (`docs/bridge.md`, section 8). The same change
  closes the two minor findings of the review: a read is no longer continued past the last address, and after reset the data lines are driven one
  clock after the chip selects.
- **Caught by:** the independent review of the bridge, in a simulation with the reviewer's own flash model. The unit tests `bridge_wrap`,
  `bridge_qpi`, `bridge_qpi_cont`, `bridge_asleep` and `bridge_dual` put the flash into one of the modes before every start. The first of them failed
  before the fix; with one of the new frames left out or made too short the test of its mode fails.
- **Why it escaped:** the flash model knows all these modes and can start in them, but only one of them was used by a board of the
  tests. The proof leaves the data lines free and says nothing about the state of the flash.
- **On the way:** a new check for lines driven from two sides failed on the first version of the fix. A flash in QPI mode and in a continuous
  read sends data right behind the first eight clocks, and the bridge still drove the lines for one cycle.

## 13. The test bench of TINY passed on unknown levels that no pin had changed to (2026-12-26, M7)

- **Symptom:** on the final layout all three tests of the netlist with delays failed, although its outputs were those of the RTL in
  every cycle. The RAM model reported one violation each time, 6.7 ns after the start of the simulation: "CE# is unknown or floating".
- **Root cause:** at time 0 the reset goes low, and with the delays of the layout the eight pads leave their unknown state one after
  the other, between 1.8 and 2.1 ns. `flow/tiny/test/tb.v` copied the whole vector of eight pins to the board whenever one of them changed,
  and so it passed on the unknown level of a neighbour that was still waiting for its own first change.
- **Fix:** the test bench copies each pin by itself. The checks are unchanged: a pin that becomes unknown later is still reported.
- **Caught by:** the test itself, on a hosted runner. A run of the first 200 ns that prints every change of the pins showed the reason.
- **Why it escaped:** in the RTL and in the netlist without delays all pins change at the same moment. An earlier layout passed with its delays;
  the order in which the pins change depends on the layout.

## 14. A simulation that was killed counted as a fault that was found (2026-12-27, after M8)

- **Symptom:** none in a recorded result. With every simulation killed on purpose, the campaign of the seeded faults reported "found" for the RTL
  without a fault.
- **Root cause:** `scripts/faults.py` took every failed run of the directed tests and of the random programs as a hit. A run that is killed because
  the memory is used up fails too, but no checker has said anything.
- **Fix:** a layer finds a fault only if one of its checkers has reported it; otherwise the row says "no result".
- **Caught by:** a review of all scripts for what they make of a killed run, when the memory ceiling (`scripts/limit.sh`) was added. `make limits` has the
  test.
- **Recorded results:** not affected. Each of the 38 hits in `results/faults.txt` names the checker that reported it. The layers that use proofs
  go by the marker files of the prover and were never open to this.
- **Why it escaped:** the control run without a fault shows false alarms, but nothing was killed in it.

## 15. `make test` failed on a machine whose Nix cache was empty (2026-12-27, after M8)

- **Symptom:** the full test stopped in its first step on a hosted runner: `check_env.sh` reported LibreLane as not the pinned version. The same
  commit passed everywhere else.
- **Root cause:** the script took the first line of a tool's output as its version. On the first use Nix prints messages of its own while it fetches the
  shell, and one of them came first.
- **Fix:** each row of `scripts/check_env.sh` has a pattern for the line in which the tool prints its version, and only that line counts. The Nix shells are
  entered once before the rows are run side by side. The script also checks its own patterns: one that matches an error message or a message of Nix is a failure.
- **Caught by:** the full test on a hosted runner. An empty cache directory reproduces it on any machine.
- **Why it escaped:** the shells were in the cache wherever the check had run before.

## 16. Twelve seeded faults were credited to properties that had not found them (2026-12-27, after M8)

- **Symptom:** `results/formal/props_mutants.txt` had each fault as found "by the property group it is meant for". In 12 of 54 rows for the core and the macro
  the statement that failed was an assertion inside the RTL. No statement of the groups `insn` and `bus` had ever failed on a fault.
- **Root cause:** `scripts/props.py` compiled the assertions of the RTL into every run and accepted any failing statement.
- **Fix:** for a group of the core, the assertions in the RTL and the statements of other groups are removed from the runs with a fault. 11 of the 12 are then
  found by a statement of their group. The twelfth, `e_csr_register`, is found by group `trap` and was listed under `csr` by mistake
  (`docs/formal.md`, section 5).
- **Caught by:** a final reading of the result files against the documents by somebody who had not written either.
- **Why it escaped:** the file always named the failing statement, but nothing compared it with the group. The properties were right; the evidence
  that they can fail was weaker than the text said.

## 17. The test of the memory ceiling expected more of the kernel than it promises (2026-12-27, after M8)

- **Symptom:** `make limits` failed on a hosted runner. Two processes that are over the ceiling only together were both killed; the test expected that
  one of them goes on.
- **Root cause:** the test, and the comment in `scripts/limit.sh`, took the behaviour of one kernel for a rule. When the control group is full the kernel
  kills the largest process. The other one keeps asking for memory, and if that of the first is not back yet, it is killed as well. On the development machine
  (Linux 6.6) that never happened in 40 tries, on the runner in 28 of 40, and in 15 of 40 if one process already had its memory when the other started.
- **Fix:** the comment says what is guaranteed, and the test checks that: two processes below the ceiling both run; of two above it at least one is killed and
  nothing else happens; a small process beside a large one goes on (20 of 20 on the same runner). What the script does is unchanged, and the ceiling had held in every case.
- **Caught by:** the first full test on a hosted runner after entry 15 was fixed.
- **Why it escaped:** the test had run on one machine only.
- **Recorded results:** not affected. A killed run counts as not run, whether it is one or two.

## 18. The self-test of the FPGA system could pass with a reset button that does nothing (2026-12-27, after M8)

- **Symptom:** none in a run. A reader found that 15 of the 25 runs with the button pressed in simulation would also have passed if the system had ignored it.
- **Root cause:** `scripts/fpga.py` looked for the last line of the program after the button was released. A program that simply goes on prints
  that line there as well. Only a press near the end of a run or after it showed the difference.
- **Fix:** the first line of the program has to come after the release too. It has begun before the earliest of the presses, so a program
  that goes on cannot print it again.
- **Caught by:** the seeded fault `button_ignored` (`fpga.sh faults`), with the first press that it tries, in cycle 51,791 of 362,538. Before the change that press would have passed.
- **Why it escaped:** no fault had been seeded into the FPGA system yet. There are 13 now, and all are noticed.
- **Recorded results:** none existed yet, and the design was right: all 25 presses pass the stricter test.

## 19. The delay simulation of the FPGA netlist used wrong delays and left out checks, and said that all was well (2026-12-28, after M8)

- **Symptom:** the routed self-test did not start in Vivado's simulator. When it did, the simulator reported five hold violations at address pins of the
  block RAMs, all in the picosecond of the clock edge, although the timing analysis has none.
- **Root cause:** properties of the simulator (2025.2.1) that `scripts/fpga.py` did not allow for. It reads the delay file without a complaint and then:
  1. turns short glitches of the logic into unknown values, which spread, unless a second option for short pulses is given;
  2. does not use the delays of wires into the pins of a bus: 1,879 of 28,705 wires in the 90 MHz layout, where this was found, among them every address of
     the block RAMs, where many of the slowest paths end;
  3. checks only bit 0 of a bus for setup and hold. The five violations came from these checks. Two of them were followed up and are false: the recorded
     address had not changed for 8.6 ns before the clock edge and did not for 2.1 ns after it. What sets them off is not known;
  4. gives most paths in a carry chain cell the delay of another path of the cell: about four of five of the 4,073 paths in the 107.5 MHz layout, by up to 0.38 ns;
  5. swaps the two limits of the check that a reset ends early enough before a clock edge, so a reset that ends too late is not reported;
  6. can give two cells that drive bits of one bus the same delay if they switch in the same picosecond: up to 0.17 ns too early in this netlist;
  7. uses the loosest limits together with the smallest delays, which left the enables of the block RAMs without a setup check in the fast corner.
- **Fix:** all four pulse options, as in Vivado's own runs, and `fpga/tb/explicit_delays.py` for the rest. It moves the delays and limits of points 2 to 4 into the
  netlist, as instances of `rvp_bus_pins.sv` and `rvp_carry4.sv`, swaps the limits of point 5, gives each cell of point 6 a net of its own, and writes the strictest limits
  into the file. It stops if one wire, path or limit does not find its place. A further run with a clock that is too fast has to report violations at flops and
  at both ports of the block RAMs.
- **Caught by:** looking into the five messages instead of leaving them out (1 to 3), and independent readers who measured the cells of the netlist one by one (4 to 7).
  They found every path of the 6,221 lookup tables, multiplexers, flops and buffers, both ports of the 32 RAMs, and the more than 22,000 wires that they could observe within 1 ps of
  the delay file in both corners, with point 6 corrected. All 4,073 paths of the carry chains were measured the same way after the fix.
- **Why it escaped:** the simulator prints "SDF backannotation was successful", and the script took that for the proof that all delays are there. The same line comes,
  without a warning, when a wire in the file ends at a cell that does not exist. Entry 11 is the same mistake with another simulator.
- **Recorded results:** none existed yet, and the timing analysis does not depend on the simulator.

## 20. After a failed write-back the data cache took the line for clean, and the next fetch ran the old code (2026-12-28, caches)

- **Symptom:** a program stores new code, executes FENCE.I and jumps to it, and the memory refuses the line. The first fetch gets the
  error, as [cache.md](cache.md) section 3 said. If the core throws that fetch away, because it lies behind a taken jump, or comes back
  from the trap, the next fetch of the line returns the old instruction without an error, and the core runs it.
- **Root cause:** `rvp_dcache` cleared the dirty bit when it handed the line to the write unit, not when memory had confirmed the
  write. The line stayed valid and looked clean, so the next request to clean it was answered at once.
- **Fix:** a cleaned line stays dirty until the response is good. Every later clean tries again.
- **Caught by:** both independent reviewers of the caches, from the document, each with a program of their own. Now by the caches alone with `+wberr`
  ("a clean line differs from memory").
- **Why it escaped:** entry 22.

## 21. The error of a failed write-back was lost if it came before the data cache got to the waiting fetch (2026-12-28, caches)

- **Symptom:** a dirty line is evicted and the core fetches from it while it is on its way to memory. If the write fails while the
  data cache is still busy with its own miss, or in the one cycle in which it compares the clean, the fetch gets the old code without an error.
- **Root cause:** `rvp_dcache` looked at the error only in state WAIT, in the cycle of the response.
- **Fix:** a flop remembers that the line of the waiting clean could not be written, until the clean is answered.
- **Caught by:** the same two reviewers, by sweeping the time of the response against that of the fetch. Now by the caches alone with
  `+wberr` ("error of a fetch"), and the case is one of the counted situations.
- **Why it escaped:** entry 22.

## 22. The test of failed write-backs could not fail (2026-12-28, caches)

- **Symptom:** the random test on the caches passed with entries 20 and 21 in the design, in every seed, and with all 28 situations met.
- **Root cause:** two mistakes in the testbench. The memory model answered with an error but wrote the data all the same, so memory never
  held old code. And the expected error of a fetch was read from the signal of the data cache that the design itself uses,
  so an error that the design lost was not expected either.
- **Fix:** the memory does not write what it refuses. Which line was refused is taken from the bus, and what each fetch and load has to get follows
  from that.
- **Caught by:** the reviewers, who asked why the test had not found the two bugs. With the fix the old RTL fails.
- **Why it escaped:** no fault had been seeded into the caches yet. The same readers put in faults of their own and found six more that the tests did not see: a fetch that is
  never answered while loads go on, an uncached load that is too wide or done twice, a write that waits for a ready, `EXOKAY` taken for an error,
  and the wrong way replaced. The RTL was right in these points. Each has a check now that fails with the fault.

## 23. The protocol checker never looked at the memory's half of the reset rule (2026-12-28, after M8)

- **Symptom:** none in a run. A fault put into the data cache, `ready` high during reset, was found by no test, although `tb/bus_checker.sv` has an assertion for exactly that
  (rule P8: a memory gives no response and no `ready` while it is in reset).
- **Root cause:** the checker said `if (rst_ni) a: assert (...); else b: assert (...);`. The pinned Verilator 5.054 and Icarus Verilog take that `else` for the one of the assertion,
  which runs when the assertion fails, and not for the one of the `if`. So `b` was never looked at in reset. Yosys and a newer Verilator take it for the one of the `if`.
- **Fix:** `begin` and `end`. It was the only place of this form. The test benches also hide the first clock edge from this check, as they did for the signals of the core:
  before it a simulated flop has not seen its reset yet.
- **Caught by:** the seeded faults of the caches (`dc_ready_in_reset`), then confirmed on a small example, on which the tools disagree.
- **Why it escaped:** the faults of [verification.md](verification.md) section 6 are faults of the core. None was in a memory.
- **Recorded results:** the proofs are not affected: Yosys makes the same logic from the old and the new checker, and the 49 property runs of the
  core pass again with the new one. The simulations of the core, of the TINY system, of the FPGA system and of the caches
  pass with the check, so it had hidden nothing.

## 24. The proofs of the caches could not see four kinds of faults (2026-12-28, caches)

- **Symptom:** all 31 runs of `scripts/cache_props.py` ended as required, and all 20 faults put into the RTL for them were found. A final review put in faults of its own, and four kinds passed: an answer that no request
  asked for, a cache that stops for ever because it does not take a beat or a write response, an uncached fetch that is read from the bus twice, and the failure
  of a victim's write that the write unit itself forgets.
- **Root cause:** in the first two, an assumption that a wrong output of the design can make false. A solver drops every trace in which an assumption does not hold, so the trace that
  shows the fault was dropped with it. The limit on outstanding requests in `tb/bus_checker.sv` was written as a difference in 8 bits: an answer without a request makes it 0 - 1 = 255, which is over the
  limit, and in these proofs the limit is an assumption. The time limits assumed that the bus completes a handshake in time, and a handshake
  also needs the ready of the cache. In the third nothing counted the reads of a fetch, only those of loads, although the document said "every uncached access".
  In the fourth the expected error came from a register of the design and not from the bus.
- **Fix:** the limit is written as a sum. The time limits assume only what the bus decides, that it offers the beat or the response. `p_dev_fetch` counts the reads of an uncached fetch, and
  the failed write is taken from `BRESP`. The proof on the core behind the time limit of a fetch now allows a reset at any time, as the document already said of it.
  A second look at the corrected properties found one hole of the same kind that was left: if the design refuses a beat while both caches read, the bus has to hold that beat (X1), and so could not keep the time
  limit of the other read. The limits now allow for a beat that is held.
- **Caught by:** the reviewers' faults, which are now seven more in `scripts/cache_props.py --mutants`. Each fails in the property meant for it. The design was right: all 31 runs
  end as required with the corrected properties.
- **Why it escaped:** the 20 faults had been chosen by the author of the properties, from what the properties were meant to see. The rule since then: an assumption may only speak of signals that the other side drives.
- **Recorded results:** the proofs of the core and of the serial-memory bridge are not affected. There the same limit is asserted, or the rule against answers without a
  request is itself an assumption about the memory.

## 25. The simulations of the caches could not see a short address, a wrong error pin, or a cache that is slow or forgets lines (2026-12-28 and 29, caches)

- **Symptom:** three rounds of reviewers put faults into the RTL that all simulations passed.
  - First: a comparison of tags without some address bits, an instruction cache that takes a fetch only every second cycle, one that throws a line away at its first hit, a top module that never raises `wb_err_o`,
    and a write unit that misses most of the failed writes.
  - After the corrections for these: a cache that throws away both lines of a set at every miss, one that never keeps what comes into its second way, a load answered with the last beat of its line.
  - After those: a write-back to an address without its upper bits, which destroys another line; `inv` and stored tags without them; needless waiting for the write unit; a synchronous reset in the write unit; and a top module that does not
    pass on its `TIMER_BASE`.
- **Root cause:** what the benches never did, and what nobody judged.
  - The memory of the benches ended after 4 MiB in each half. Lines above that were asked for but answered with an error, so none was ever kept, dirty, or written back. In the default shape the random cached
    addresses did not even differ in bits 14 to 21.
  - There was one reset, at the start, and one set of parameters.
  - `wb_err_o` was compared once, after the end of a run with a hundred or more refused writes, and the memory around the top module never refused one.
  - A cache that forgets or is slow gives right results. Its cycles were measured, but nothing had a verdict on them.
  - The 30 situations were counted over all six shapes together, which hid that the default shape never met one of them: the case of entry 21.
- **Fix:**
  - For the caches alone, memory behind the copies of the lines that differ in any one address bit from 2 to 30, used as often as the lines themselves; the reset at random moments, also between two clock edges; `wb_err_o` compared in every cycle with
    what the bus said; all 30 situations in every shape, with requests aimed at the line that is being written.
  - Four more rules in `cache/tb/cache_monitor.svh`: a line leaves a cache only when a miss takes its way or by an `inv` (C8), every answer comes in the cycle that the document promises and nothing waits without a reason (C9), a line that has
    come in stays (C10), and the caches send each other messages only for a request that waits (C11).
  - `cache.py pace` runs two programs and compares their cycles with the recorded ones, to the cycle. `cache.py params` checks the default shape of the top module and runs a test with other values of `RESET_PC` and `TIMER_BASE`.
    A run on the top module has its first line refused.
  - The memory model writes a burst beat by beat, and puts garbage on the write response as soon as it is taken, as its own comments had said.
- **Caught by:** 30 faults in `scripts/cache_faults.py` that go back to the reviewers. The design passes all of it: its RTL has not changed. For the design itself the third group was less open than it looks: six of its faults, those in the upper address
  bits of cached lines and the synchronous reset, were tried by hand on the proofs, and each breaks a proven property. But the proofs are about small shapes, and the default one is only simulated.
- **Why it escaped:** the same as in entry 24: the first faults were the author's. What helped most in the end was to go through the document sentence by sentence and to ask of each which check would turn red.

## 26. A test run could use the simulator of another RTL (2026-12-28, caches)

- **Symptom:** a reviewer ran the caches with a faulty copy of the RTL (`RVP_CACHE_DIR`), and all tests passed.
- **Root cause:** `scripts/cache.py` built the simulator again only if a source was newer than it. The copy was older, so the simulator of the good RTL ran. The other way round the good RTL would have been
  tested with the simulator of a faulty copy, and `--save` would have written the result down. `scripts/sim.py` had the same rule for `RVP_RTL_DIR`.
- **Fix:** both compare the contents of the sources with those of the last build, and `cache.py` the command as well. `cache.py` refuses `--save` with a copy, as `cache_props.py` already did, and
  so does every script that takes the core from `RVP_RTL_DIR`.
- **Caught by:** the reviewer's run: the same faulty copy now fails.
- **Recorded results:** not affected. The campaigns with faults give each copy a folder of its own, and all results of the caches are recorded again but the FPGA build, which uses no simulator.

## 27. The checks around the branch target buffer had a false alarm and two blind spots (2026-12-30, branch prediction)

- **Symptom:** three points from the review of the design, before the RTL was reviewed. None is an error of the RTL.
  - `tb/irq_latency.sv` stops a correct core: an interrupt that becomes visible while a CSR instruction in EX is redirected, because IF had taken it for a jump, is handled after 6 cycles. The monitor demanded 5.
  - No proof and no test failed for a core that undoes every right prediction, or tells the buffer something wrong, or lets IF idle. Such a core computes the right results, only later.
  - Apart from a branch that is not taken this time, and from code that was changed, the real buffer is wrong only where two instructions share an entry and a tag. Random programs are too short for that, and what they overwrite is never a jump, so in them every wrong prediction was of the first kind.
- **Root cause:** the monitor treated "EX redirects" and "taken transfer" as the same thing, which they were until now. The properties were about what instructions do, and a prediction does nothing.
- **Fix:** the CSR instruction keeps its row in the monitor. The group `guess` of `formal/props/core_props.sv` states when EX redirects, what the buffer hears and when IF asks. In the configuration `btbx`
  `tb/btb_random.sv` takes the place of the buffer and answers at random, so ordinary programs meet every kind of wrong prediction.
- **Caught by:** `p03_predict_irq` fails with the old monitor and passes with the new one. Seven of the planted faults cost only time, and `guess` finds them.
- **Recorded results:** not affected. The monitor was too strict and never too lenient, and nothing with a buffer had been recorded.

## 28. A property asked the core where it had gone (2026-12-30, branch prediction)

- **Symptom:** none in a run. The review of the predictor's RTL planted a fault in a copy: the mark "IF went on at a predicted address behind this instruction"
  also stood at the instruction ahead of the jump. EX then undoes a right path, two cycles each time, 3 % of the cycles over eight programs. Every group of
  properties passed, and so did the directed and random programs. The review's second fault, a request that comes a cycle late after a redirect, passed the proofs as well.
- **Root cause:** group `guess` says when EX redirects, and that depends on where IF had gone. What it took for the place where IF had gone was
  the mark itself, checked in one direction only. And its statements about requests left out the cycle of a redirect, which the documents did not mention.
- **Fix:** the group keeps its own mark for each instruction, made from the requests on the bus and the answers of the buffer, and compares. Two more statements
  demand the request for the new address in the very cycle of a redirect or flush (commit `bb477d4`). They hold for the core as it is.
- **Caught by:** both faults are now planted for this group (`btb_flag_early` and `btb_late_target`), and it finds them. `p01_predict` finds the first one too, with a jump
  behind an instruction that waits in ID.
- **Why it escaped:** the faults planted before were all of the kind the author had thought of when writing the statements. The unit test of the fetch stage and the model behind
  `scripts/predictor.py cycles` did find the first fault, so the RTL was not open, but the documents claimed the proof.

## 29. Four counterexamples were not recognised (2026-12-30, branch prediction)

- **Symptom:** `props.sh --mutants` on a hosted runner: "89 runs, 85 as required". Four faults in the buffer had the verdict FAIL, as they should, but "none" in place of the statement that failed.
- **Root cause:** the script takes the name of the statement from the log. These statements are in a generate loop, and the log writes its name with a space in it, which the pattern did not allow.
- **Fix:** the pattern allows it (commit `bb477d4`).
- **Caught by:** the complete run, which counts a fault only with the name of the statement; the review reported it at the same time.
- **Why it escaped:** the faults had been tried in groups before, and the verdict FAIL was read, not the last line.

## 30. Two commands that rebuild the layout results stopped half way (2026-12-30, branch prediction)

- **Symptom:** none, because nobody had run them since the change. `make gds` would have emptied `results/full/final/` and stopped before the proof of the netlist, and `make layouts` would have
  stopped before it wrote the table of runs. `make reproduce` calls both.
- **Root cause:** two leftovers of the target buffer. The reported layout is made from an older commit since then, but `scripts/equiv.py` refused to record a proof for any other RTL
  than the one checked out. And the step that measures the depth of the logic made up its own list of arguments, in which the size of the buffer was missing.
- **Fix:** the proof takes the RTL of the layout and names it in its result, as it had read it from there all along. The depth step gets its arguments from the parser of the `run` command,
  so that a new option cannot be forgotten there (commit `e16077c` and the one of this entry).
- **The repair broke another step.** The same commit replaced the list of the older RTL's layouts in the 16 ns comparison, where it had to add to it. One of five was lost, and the comparison refuses lists that
  do not match, so `make layouts` still stopped. The last readers found it by replaying the step on the list of layouts. It is corrected (commit `d5b6e4e`), and the report step was then run from start to end: all its result files came out as they were recorded.
- **Caught by:** a reader of the scripts, who compared the ids and the names of the arguments. Both steps were run after that, the first with the layout that has a target buffer, but the second only in parts. That is how its other error stayed.
- **Why it escaped:** these commands take hours to days, so they are not part of `make test`, and the results they write were still the right ones.
