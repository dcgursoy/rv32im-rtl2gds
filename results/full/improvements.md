# Timing changes to the RTL of FULL

What the layout reports showed, what was changed, and what each change was worth. The rules are in section 9.1 of
[spec.md](../../docs/spec.md): a gain is claimed only if the ranges of the layouts before and after do not overlap and
the report shows a structural reason. Percentages are changes of the clock frequency, medians of a cluster.

**In short.** The core needs 16 to 18 ns where it needed 19 to 22, which is 21 to 26 % more clock at the same number of
cycles. The first two changes made that difference. The later ones moved the limit from one path to the next, and the net
gain after the second change is inside the scatter of place and route.

| File | Contents |
|---|---|
| `clusters_20ns.txt`, `clusters_17ns.txt`, `clusters_16ns.txt` | the period each version needs, side by side, and the slowest path of every layout |
| `groups_20ns.txt`, `groups_17ns.txt`, `groups_16ns.txt` | the slowest path into each group of registers and pins, per version |
| `depth.txt` | how deep the logic of each version is after synthesis |
| `runs.tsv` | one row for every layout |

## The versions

| | Commit | Change | Cycles |
|---|---|---|---|
| base | tag `baseline-full` | the core as it was verified, before any post-route report was read | |
| M | `3c4ee57` | multiplier: partial products and running sum reduced by carry-save adders, one carry-propagate adder | same |
| F | `ee641e0` | forwarding: register numbers compared in ID, four registered selects | same |
| T | `64a2fed` | target of branches and JAL added in ID | same |
| R | `14b5d8b`, `751ec3f` | data address from the `rs1 + imm` adder instead of the ALU; the timer's region compare no longer in the ready of the core; review | same, but a timer access takes one more if the slave on the pins is not ready |
| I | `11d6616` | the adder of T takes its immediate from the instruction word, not from behind the check for illegal instructions | same |
| J | `c38cf00` | the data fields of ID/EX and EX/MEM load whenever their stage can take something; only the valid bit waits for holds, redirect and flush | same |

J is the final RTL, except for one comment that the review corrected (`7f12cd7`). The benchmarks take the same number of
cycles on all versions, so CoreMark per second is proportional to the clock: 2.369 CoreMark/MHz at `-O2`.

## Result

Period needed at the slow corner (1.60 V, 100 °C) with extracted wires, in ns: median of five layouts, and the
range. "Pins" is the port-limited period, "Both" the larger of the two in each layout. At 17 ns the flow has its standard
settings without setup buffering, at 16 ns those of the final layout.

| 17 ns | Register to register | Pins | Both | Against the version before | Against the baseline | Cell area, µm² |
|---|---|---|---|---|---|---|
| base | 21.72 (21.66 to 22.30) | 21.30 (20.71 to 23.02) | 22.28 (21.66 to 23.02) |  |  | 184,975 |
| M | 18.40 (18.26 to 18.89) | 17.93 (17.57 to 19.17) | 18.40 (18.26 to 19.17) | +21.1 %, ranges apart | +21.1 %, ranges apart | 184,244 |
| F | 17.63 (17.41 to 18.00) | 16.27 (15.90 to 16.54) | 17.63 (17.41 to 18.00) | +4.3 %, ranges apart | +26.3 %, ranges apart | 176,671 |
| T | 18.54 (18.00 to 19.18) | 17.13 (16.48 to 18.10) | 18.54 (18.00 to 19.18) | -4.9 %, ranges apart | +20.2 %, ranges apart | 176,711 |
| R | 17.57 (17.52 to 18.01) | 17.99 (17.48 to 18.16) | 18.01 (17.88 to 18.16) | +3.0 %, overlap | +23.7 %, ranges apart | 178,181 |
| I | 17.19 (17.04 to 17.26) | 16.33 (15.99 to 17.62) | 17.19 (17.11 to 17.62) | +4.7 %, ranges apart | +29.6 %, ranges apart | 181,031 |
| J | 17.70 (17.18 to 18.35) | 16.30 (15.81 to 16.76) | 17.70 (17.18 to 18.35) | -2.9 %, overlap | +25.8 %, ranges apart | 173,906 |

| 16 ns | Register to register | Pins | Both | Against the version before | Against the baseline | Cell area, µm² |
|---|---|---|---|---|---|---|
| base | 19.23 (19.10 to 19.47) | 18.02 (17.93 to 18.58) | 19.23 (19.10 to 19.47) |  |  | 189,771 |
| M | 16.45 (16.22 to 17.46) | 15.01 (14.82 to 16.24) | 16.45 (16.22 to 17.46) | +16.9 %, ranges apart | +16.9 %, ranges apart | 186,362 |
| F | 15.76 (15.41 to 16.25) | 13.56 (13.27 to 14.28) | 15.76 (15.41 to 16.25) | +4.4 %, overlap | +22.1 %, ranges apart | 178,467 |
| T | 17.17 (17.13 to 17.41) | 14.83 (14.62 to 15.10) | 17.17 (17.13 to 17.41) | -8.2 %, ranges apart | +12.0 %, ranges apart | 179,898 |
| R | 16.65 (16.22 to 17.43) | 16.21 (16.08 to 16.61) | 16.65 (16.22 to 17.43) | +3.1 %, overlap | +15.5 %, ranges apart | 181,504 |
| I | 15.39 (15.17 to 15.61) | 16.24 (14.40 to 16.78) | 16.24 (15.30 to 16.78) | +2.6 %, overlap | +18.4 %, ranges apart | 181,160 |
| J | 15.94 (15.81 to 16.28) | 14.97 (14.83 to 15.36) | 15.94 (15.81 to 16.28) | +1.8 %, overlap | +20.6 %, ranges apart | 175,232 |

**Which changes count.** Each against the version before it, at 17 ns:

| Change | Clock | Worst path before | Worst path after | Verdict |
|---|---|---|---|---|
| M | +21.1 %, ranges apart | multiplier state to EX/MEM, 29 cells | register compare to EX/MEM or IF/ID, 18 cells | counts |
| F | +4.3 %, ranges apart | register compare to EX/MEM or IF/ID, 18 cells | forwarding select to the same registers, 20 cells | counts, with a reservation: the path is another one, but it does not have fewer cells. The mapper used the room for a smaller netlist, 4.1 % less cell area |
| T | -4.9 %, ranges apart | forwarding select to IF/ID, 20 cells | the same, 24 cells | a loss |
| R | +3.0 %, overlap | forwarding select to IF/ID, 24 cells | several, 26 cells; the address pins | not shown |
| I | +4.7 %, ranges apart | instruction word through decoder and adder to ID/EX, 26 cells | forwarding select to the timer, 18 cells | counts against R. Most of it is what T had lost: against F it is +2.6 %, inside the scatter |
| J | -2.9 %, overlap | see below | see below | not shown |

So three changes pass the test against the version before them, and only two of them, M and F, are a gain that lasts. F
and J need the same period within the scatter (17.63 and 17.70 ns, and 15.76 and 15.94 ns). J has 1.8 % less cell area
than F at 16 ns, with the ranges apart, and meets 16 ns in three of five layouts, F in two and I in one.

## Each path that was examined

Delays are from the clock edge to the slowest pin of a group of registers, medians of the 17 ns clusters (`groups_17ns.txt`)
unless another clock is named.

**M. Multiplier.** In the baseline the slowest paths ended in EX/MEM and in the multiply/divide state: 21.1 ns with 29
cells and 22 buffers. The partial products of a step and the running sum went through two carry-propagate adders one
after the other. With carry-save adders in front of a single adder the path into EX/MEM has 18 cells and takes 17.7 ns,
and it no longer starts in the multiplier. The other paths became faster too: the way into the fetch state went from 20.6 ns
to 17.5, although nothing on it was changed. The section on the mapper below says why.

**F. Forwarding.** After M the slow paths began in ID/EX with the comparison of the register numbers, which
decides the operand multiplexers and with them everything in EX. The comparison is now made one stage earlier and its result
is a flop. The path into EX/MEM went from 17.7 ns to 16.7, those to the pins from 13.7 and 14.0 ns to 12.4.

**T. Branch and JAL target in ID.** The slowest group was now the way from the operands through the target adder and the
redirect into IF/ID and the fetch state. The adder for `pc + imm` moved into ID, so the target of a branch is a flop. The paths
it was made for did not become faster (into the fetch state 16.9 ns before, 17.9 after), and nearly every other path became
four to five cells deeper.

**R. Data address and timer select.** Slow paths went through the ALU to the data address, through the compare
with the timer's region into the ready, and from there into the stall logic. The address now comes from the adder that JALR
uses, and the compare is no longer in front of the ready. The paths into IF/ID went from 17.0 ns to 14.4 and those into the fetch
state from 17.9 to 15.8, as intended, but the limit moved to the address pins.

**I. The adder of T without the decoder in front.** The new adder of T got its immediate from the decoder, behind the check
for illegal instructions, so decoder and adder were in series between IF/ID and ID/EX. The adder now takes the immediate from
the instruction word, where one bit of the opcode chooses between the two formats. At 16 ns the register-to-register
period fell from 16.65 to 15.39 ns, with the ranges apart. The slowest path then started at a pin.

**J. Register enables.** That path went from `dmem_rsp_valid_i` through the stall logic into the enable of the data fields of
ID/EX, which waited for the holds, the redirect and the flush. Only the valid bit needs to. At 16 ns the period of the pins fell
from 16.24 to 14.97 ns, and register to register rose from 15.39 to 15.94. The two are balanced now, and the larger one is
not separated from that of I.

## What the mapper does with a deep path

The mapper (ABC) finds the depth of the deepest path of the whole network and then saves area everywhere else up to that
depth. So one deep path makes all others slower, and removing it makes all others faster. `depth.txt` has the numbers: 42
levels in the baseline, 31 after M, 30 after F, 35 after T, 27 after I. This explains why T slowed down paths it did not
touch, and why M helped paths outside the multiplier.

Depth alone does not predict the layout. J has 30 levels against 27 of I, and the same period. The mapper knows neither the
wires nor the time at which a pin arrives.

## What the clusters show and what they do not

- **Three clocks.** At 20 ns the later versions meet the clock, the flow has no reason to go on, and differences between
  them disappear or turn around: J is slower there than R. The comparison was therefore repeated at 17 ns, which no version
  meets, and at 16 ns with the settings of the final layout (`flow/full/timing.json`).
- **No setup buffering at 17 and 16 ns.** At 20 ns the setup repair had put up to 48 buffers into the slowest path of the
  baseline, whose timing was out of reach. That makes the baseline look worse than its logic is.
- **Members.** Five layouts of each version, with the same five combinations of utilisation (44 to 45.5 %) and variant. A
  variant renames instances and nets and changes no logic. About two thirds of the cells or more are then placed among other
  neighbours, and the period moves by up to 1.5 ns. Single layouts would have shown almost any order of the later versions.
- **Synthesis is not part of the scatter.** Every variant gives the same depth after synthesis (`depth.txt`). The mapper does
  react to the RTL in ways that have nothing to do with the intention of a change, and the clusters count that as an effect of
  the change.

## Changes that were not made

| Idea | Why not |
|---|---|
| A register between the branch decision and the fetch address | Every taken branch and jump would cost a third cycle. They are 12.8 % of CoreMark's instructions at `-O2` and 10.8 % in the tuned build (`results/bench/cpi.txt`), so CoreMark per MHz would fall by 8.1 % and 7.1 %. The path is not alone at the limit, so the clock would not rise by as much. |
| Multiplier with 4 bits per cycle | Measured. 2.175 instead of 2.369 CoreMark/MHz (`results/bench/mul_step.txt`), 8.2 % less, for a layout at 18 ns that needs 18.88 ns instead of 18.96 (one layout each). The core is 7.2 % smaller. |
| Multiplier with 16 bits per cycle | Measured. 2.480 CoreMark/MHz, 4.7 % more, but the layout needs 20.71 ns instead of 18.96 (one layout each) and the core is 6.7 % larger. CoreMark per second is 4 % lower. |
| JAL resolved in ID | Saves a cycle for each JAL. All jumps together, JALR included, are 2.7 % of CoreMark's instructions, so at most 1.8 % of the cycles. It puts a second redirect source in front of the fetch address, which is one of the paths at the limit. |
| Static prediction of backward branches | Could save at most the 13.9 % of the cycles that taken branches cost. It is a change of the architecture with a misprediction path to verify, not a timing fix, and has not been tried. |
| Faster multiplier or divider stage by an extra cycle | The multiply takes 8.9 % of CoreMark's cycles at 5 cycles each; a sixth would cost 2.2 % of all cycles. After the first change its paths were no longer alone at the limit. |
