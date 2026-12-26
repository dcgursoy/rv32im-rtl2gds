# Independent reviews

| File | Reviewed | Reviewers | Result |
|---|---|---|---|
| `spec-rev0.1-findings.tsv` | specification 0.1 | 8 | 93 findings confirmed |
| `spec-rev0.2-findings.tsv` | specification 0.2 | 6, every finding checked by a second reviewer | 56 findings, no blocker |
| `rtl-m1-findings.tsv` | RTL of milestone M1 | 4 | 19 findings (12 different ones), no blocker |

The RTL reviewers got the specification and the RTL and nothing else: no testbench, no properties,
no test results. Each wrote a model or properties of their own from the specification.

| M1 review | Own checks, all without a mismatch in the end |
|---|---|
| Fetch unit and bus protocol | `rvp_fetch` proven equal to a model of section 5.3 by induction at each depth; data interface rules proven; 10,500 random programs (18 million instructions) against an own ISA model; combinational paths taken from the netlist |
| Pipeline control and hazards | cycle model of sections 5.3 to 5.10 compared on both request channels for 270 million cycles; operand, PC and bus rules proven by induction (k = 2); 11 of 11 seeded faults found |
| Decoder, ALU, instruction semantics | formal comparison of one instruction from reset over all 2^32 words; 9.6 million random records against an own model; 4 of 4 seeded faults found |
| Trace port, reset, coding rules | every trace field compared with an own model on 3.4 million records with resets in the middle of runs; flop types and paths taken from the netlist; four-state runs |

`cycle_model/` holds the cycle model of the largest specification review.
