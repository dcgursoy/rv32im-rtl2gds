# Independent reviews

| File | Reviewed | Reviewers | Result |
|---|---|---|---|
| `spec-rev0.1-findings.tsv` | specification 0.1 | 8 | 93 findings confirmed |
| `spec-rev0.2-findings.tsv` | specification 0.2 | 6, every finding checked by a second reviewer | 56 findings, no blocker |
| `rtl-m1-findings.tsv` | RTL of milestone M1 | 4 | 19 findings (12 different ones), no blocker |
| `rtl-m2-findings.tsv` | multiply/divide unit and its use in the core | 1 | 3 minor findings |

The RTL reviewers got the specification and the RTL and nothing else: no testbench, no properties,
no test results. Each wrote a model or properties of their own from the specification.

| M1 review | Own checks, all without a mismatch in the end |
|---|---|
| Fetch unit and bus protocol | `rvp_fetch` proven equal to a model of section 5.3 by induction at each depth; data interface rules proven; 10,500 random programs (18 million instructions) against an own ISA model; combinational paths taken from the netlist |
| Pipeline control and hazards | cycle model of sections 5.3 to 5.10 compared on both request channels for 270 million cycles; operand, PC and bus rules proven by induction (k = 2); 11 of 11 seeded faults found |
| Decoder, ALU, instruction semantics | formal comparison of one instruction from reset over all 2^32 words; 9.6 million random records against an own model; 4 of 4 seeded faults found |
| Trace port, reset, coding rules | every trace field compared with an own model on 3.4 million records with resets in the middle of runs; flop types and paths taken from the netlist; four-state runs |

| M2 review | Own checks |
|---|---|
| Unit | 14.9 million operations against an own model at 8 (exhaustive), 16 and 32 bits for every `MUL_STEP`, with aborts, late advances and resets at random; the timing of the `ALTOPS` variant proven equal to the real unit; 8 of 9 seeded faults found, the ninth changes nothing (finding M-1) |
| Unit in the core | 12.2 million instructions, 3.9 million of them multiplies or divides, in 15 builds against an own ISA and bus model without a mismatch; the cycle costs of spec 5.11 and 5.14 confirmed on 2.6 million commits; all 2^25 words of the opcode decoded right; 9 of 10 seeded faults found, the tenth cannot be reached in the core |

`cycle_model/` holds the cycle model of the largest specification review.
