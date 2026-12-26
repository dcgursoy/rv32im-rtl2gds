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

Problems found in the specification before any RTL existed are not bugs in this sense. They
are recorded in the changelog at the end of `docs/spec.md`.
