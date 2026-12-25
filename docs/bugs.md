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

No entries yet: there is no RTL at milestone M0.

Problems found in the specification before any RTL existed are not bugs in this sense. They
are recorded in the changelog at the end of `docs/spec.md`.
