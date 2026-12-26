# Cycle model of the control rules

Written by a reviewer during the second spec review, from the text of `docs/spec.md` revision
0.2 (sections 5.3 to 5.12) alone, before any RTL existed. It models the fetch unit, the holds,
the flushes, rule S1, forwarding and the interrupt carrier cycle by cycle with an abstract
datapath, and compares every commit with an instruction-level reference.

It is evidence for the review, not part of the testbench, and it is not kept in step with later
revisions of the specification. The RTL is checked by the layers of section 8 of the
specification.

```sh
cd docs/review/cycle_model
python3 run_random.py -n 200                        # 200 random programs per FIFO depth
python3 run_random.py -n 200 --variant no_capture   # the same with a rule broken: must fail
python3 directed.py                                 # cycle costs and interrupt latencies
```

Other rules that can be broken with `--variant`: `csr_hold_short`, `s1_no_c2`, `s1_no_err`,
`cap_kept_only`, `hold_not_discarded`, `no_irq`.

The `out_*.txt` files are the outputs of the review run (36,000 random programs over three FIFO
depths and four instruction mixes, no failure).
