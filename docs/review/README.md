# Independent reviews

| File | Reviewed | Reviewers | Result |
|---|---|---|---|
| `spec-rev0.1-findings.tsv` | specification 0.1 | 8 | 93 findings confirmed |
| `spec-rev0.2-findings.tsv` | specification 0.2 | 6, every finding checked by a second reviewer | 56 findings, no blocker |
| `rtl-m1-findings.tsv` | RTL of milestone M1 | 4 | 19 findings (12 different ones), no blocker |
| `rtl-m2-findings.tsv` | multiply/divide unit and its use in the core | 1 | 3 minor findings |
| `rtl-m3-findings.tsv` | RTL of milestone M3 | 3 | 5 minor findings, all in the text of the specification |
| `rtl-m6-findings.tsv` | the first five timing changes of milestone M6, then the last two | 1 each | 5 and 5 minor findings, in the text, comments and assertions |
| `rtl-m7-findings.tsv` | serial-memory bridge and TINY system, then the change of the bridge that followed | 1 | 1 major and 2 minor findings, all fixed; 1 minor one about the changed bridge, documented as a limit |
| `caches-findings.tsv` | instruction and data cache: the design first, everything again at the end, then the corrected checks twice more | 2, 5, 2 and 2; the findings checked by another reviewer, those of the last two by running their faults | 12 findings (9 different ones), among them two bugs of the data cache; then 30 (25 different ones), 9 and 10 without a bug in the RTL: five holes in the proofs, the others in the tests and the text |
| `predictor-findings.tsv` | branch target buffer: the design, then the RTL with its checks, then the measurement of its clock and speed, then all texts, numbers and scripts at the end, twice | 3, 3, 2, 3 and 2; the findings of the last four checked by ten more readers | 30, 18, 25, 36 and 11 findings, some of them found twice, no bug in the RTL; one rule of the design was changed, two gaps in the proofs closed, the comparison of the clock made again with other layouts; the others are in tests, scripts and the text |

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

| M3 review | Own checks, all without a mismatch in the end |
|---|---|
| CSRs and trap state | decoder compared with an own table over all 2^32 words for all four combinations of `RV32E` and `EXT_M`; `rvp_csr` proven equal to a reference model by induction; 45.8 million instructions, up to 70% of them CSR instructions, against an own instruction-level model; 20 of 20 seeded faults found |
| Interrupts and pipeline control | cycle model of sections 3.4 and 5 compared on both request channels and the trace port for 120 million cycles in nine configurations; program order, interrupt decision, squashed requests and starvation proven by induction at every depth; latency table and cycle costs measured (findings I-1, I-2); 32 of 35 seeded faults found, the other three change nothing by the reviewer's reading |
| Timer, macro, reset, trace port, multiply/divide unit | timer and wrapper proven equal to own models by induction; 14.7 million records of `rvp_full_top` in eight configurations with 38,700 resets against own models, every trace field compared; four-state run with 2,840 resets; flop types and paths from the netlist; the divider proven equal to an own divider at 32 bits; 33 of 36 seeded faults found, two of the others masked by reading and one without effect |

| M6 review | Own checks: the RTL before against the RTL after the changes |
|---|---|
| Core | both versions side by side with free inputs, every port and trace field compared: proven equal by induction for FULL and for RV32E without multiplier at fetch depth 1 and 2; 220 million cycles with random inputs without a mismatch |
| Multiplier | whole unit proven equal by induction at 32 bits for `MUL_STEP` 1 and 2 and at 8 bits for 1, 2 and 4; for the larger steps at 32 bits the carry-save reduction is proven on the RTL text and the last step is by hand; whole unit at 8 bits with step 8 stopped without a result (this project's own proof covers it) |
| Macro with the timer | proven equal to the old macro as long as no timer request meets a low ready, and to an own model of section 4.8 without that condition; paths from inputs to outputs taken from the netlist, unchanged |
| Seeded faults | 17 of 18 found by simulation, 17 also by proof (for 3 of these the proof fails but the search for a counterexample from reset ended without one); the eighteenth changes nothing, which is proven |

| M6 review of the last two changes | Own checks: the RTL before against the RTL after |
|---|---|
| Core, macro and TINY system | proven by induction (k = 2) without an assumption about the memories or the interrupts, for FULL and for TINY at fetch depth 1 and 2: the target adder changes no register and no output in any cycle; the register enables change nothing but fields whose valid bit is 0, so cycle counts and architectural effects are the same at every depth; 3 of 3 seeded faults in the comparison found |
| Four-state simulation | 296 runs of both versions side by side; the request pins never differed (finding S-1) |

| M7 review | Own checks |
|---|---|
| Bridge | 58,000 random requests with hundreds of random resets against own models of the flash and the RAM, written without a look at those of this project; both sampling options, flash with and without its quad-enable bit, memories left in other modes; chip-select times, turnaround and the RAM's refresh limit measured |
| TINY system | own program with both fetch depths and sampling options: loads and stores of every size, eight access faults, the three interrupts, 32 resets in the middle of the program |

| M7 review of the changed bridge | Own checks |
|---|---|
| Start-up | own flash model with every mode of the data sheet, among them two that this project's model does not have (continuous reads with double data rate): each mode without wrap and with all four wrap lengths, 40 cases each with up to three resets inside the start-up, then traffic; no line driven from two sides; the first byte of every frame decoded in both framings, none is a write, an erase or a change of a mode; the RTL before the change and five seeded faults fail the same scan |
| After the start-up | old and new RTL side by side for 338,000 cycles, no difference on a pin or a response; 29,500 random requests with resets; the TINY system with both fetch depths |

| Reviews of the caches | Own checks. These reviewers also saw the testbenches, the proofs and the results |
|---|---|
| Design, 2 readers | both from what the document promises, each with a directed bench and a memory that does not store what it refuses: both found the two bugs of the data cache; faults of their own in the RTL showed six gaps in the tests |
| Final: caches and coherence, AXI4 | every state of both caches read against the document and simulated, the attributes and the timing measured on the pins; no bug found |
| Final: proofs | the proofs repeated, the bounds computed again, more than 13 faults of their own; four kinds were not seen (findings D-7 to D-10) |
| Final: simulations | faults of their own in the RTL; those that nothing noticed are findings D-14 to D-16 and D-19 |
| Second round: proofs | every assumption read and the doubtful ones tried with a fault, 30 faults of its own; one was not seen by the property meant for it (finding E-1) |
| Second round: simulations | 30 faults of its own; those that no simulation noticed are findings E-3 to E-7 |
| Third round, 2 readers | cache.md sentence by sentence, for each promise the check that would turn red, by reading only; 14 faults that they expected to pass (findings F-1 to F-10). One was a double of another. The other 13 are all found by the corrected tests; the 11 of them that lie inside the caches also ran on the caches alone as these tests were before, and all passed there |
| Final: documents | every number computed again from the result files, every git id compared, the claims of README and interview answer against the bug log |

| Reviews of the branch target buffer | Own checks. The readers of the RTL also had the testbenches and the proofs |
|---|---|
| Design: rules | cycle model of the pipeline with a buffer that changes its answer in every cycle; 9,000 random programs with faults, interrupts and wait states |
| Design: choice | own cycle model, equal to the measured cycles of all 16 runs without a buffer; the table of section 1 computed again; other candidates and seven larger programs |
| Design: effects and checks | the RTL while it was written: own latency, memory and alias tests, faults on the write port |
| RTL: fetch stage and buffer | cycle-exact model written from the document against `rvp_fetch`: 10 million cycles with random timing, redirects, errors and resets, no difference; the two guarantees of section 3 proven by induction; 12 faults of its own, 10 found and the other two without an effect |
| RTL: execute stage and core | own generator of programs whose instructions share entries and tags with jumps, with traps, faults, interrupts and seven memory timings: 130 programs, 4.4 million instructions compared with Spike, no difference; own programs for the cost table and the reach of the fetch stage |
| RTL: proofs, tests and texts | 24 faults of its own against each layer; two were seen by no proof (findings R-9 and R-10) |
| Measurement: method, scripts | the comparison of the clocks and the scripts behind it, with a draft of the section about them: why the first comparison said little (findings N-1 and N-2), and two commands that would have stopped (M-1 and M-5) |
| Final: numbers, claims, scripts | every number computed again from the result files, every statement compared with the RTL, the properties and the tables, the report step replayed; the last one found that a repair had broken another step (S-1) |
| Second round: texts, scripts | what the corrections had changed, and the results that came in between; one conclusion about the FPGA builds rested on half of the paths (D-1) |

`cycle_model/` holds the cycle model of the largest specification review.
