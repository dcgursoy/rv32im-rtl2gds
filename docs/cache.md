# Caches and AXI4 around the FULL macro

`rvp_cached_top` puts an instruction cache, a data cache and one AXI4 manager port around
`rvp_full_top`. The core, the timer block and everything else in `rtl/` are used as they are. All
new files are in `cache/`.

```
             +----------------------------- rvp_cached_top ------------------------------+
             |                    +--------------- rvp_cache_sys ---------------------+  |
             |                    |                                                   |  |
             |  +-------------+   |  +------------+  line, beats   +--------------+   |  |
             |  |             | imem | rvp_icache |<-------------->| rvp_axi_rd   |=== AR, R
             |  |             |---->|             |                |              |   |  |
             |  | rvp_full_top|   |  +--^------+--+                +------^-------+   |  |
             |  | (core and   |   |  inv|      |clean                     |           |  |
             |  |  timer)     | dmem +--+------v--+  line, beats          |           |  |
             |  |             |---->| rvp_dcache  |<----------------------+           |  |
             |  +-------------+   |  |            |  victim line   +--------------+   |  |
             |                    |  |            |--------------->| rvp_axi_wr   |=== AW, W, B
             |                    |  +------------+                +--------------+   |  |
             |                    +---------------------------------------------------+  |
             +---------------------------------------------------------------------------+
```

## 1. What it is

| Property | Choice | Parameter |
|---|---|---|
| Organisation | separate instruction and data cache, each direct mapped or 2-way, least recently used | `I_WAYS`, `D_WAYS`: 1, 2 |
| Size | sets x ways x line; the default is 64 x 2 x 32 bytes = 4 KiB each | `I_SETS`, `D_SETS`: a power of two from 2 |
| Line | 4, 8 or 16 words (2 as well, for the proofs) | `LINE_WORDS` |
| Hit | answers in the cycle after the request, one access per cycle, no wait state; only the first store to a clean line is answered two cycles later, and an access directly behind it starts three cycles later | |
| Writes | write-back, write-allocate, one dirty bit per line | |
| Misses | one at a time per cache; the word the core waits for comes first (WRAP burst) | |
| Bus | one AXI4 manager port, 32 bits of data, 32 of address, one ID bit | |
| Consistency of code and data | in hardware, section 4 | |

The address decides whether an access may be cached. Addresses with bit 31 set are cached. All
others go to the bus one by one. Loads and stores there reach the bus in program order, each exactly
once, with exactly the bytes the instruction asked for: that half is for devices, and for memory that
software shares with a device. The 64 KiB at `TIMER_BASE` (0x0200_0000 by default) are an exception: loads and stores there are answered by the timer inside
`rvp_full_top` ([spec.md](spec.md) section 4.8) and reach neither a cache nor the bus. Fetches do.

Two things for whoever connects the bus:

- Fetches are speculative ([spec.md](spec.md) section 4.3), and here they share the bus with the data.
  Code in the uncached half must not end closer than four words in front of a register that a read
  changes, or the device has to answer reads marked as instruction (`ARPROT[2]` = 1) with an error. With a branch target buffer in
  the core (`BTB_ENTRIES`, 0 by default) the distance is no longer four words but up to two blocks of 16 KiB
  ([predictor.md](predictor.md) section 5).
- The subordinates on the bus have to be reset together with the core, by `rst_sync_no`, as rule P8
  says: a beat of a read from before the reset would be taken for one of the first line.

## 2. Rules both caches keep

On the side of the core, the slave's rules P1 to P9 of [spec.md](spec.md) section 4.2. On the bus,
the AXI4 rules (ARM IHI 0022), in particular:

| Rule | Statement |
|---|---|
| X1 | A valid stays 1, and what belongs to it stays unchanged, until the handshake. |
| X2 | No valid waits for a ready, neither its own nor that of another channel: write data are offered together with the write address. No output depends combinationally on an input. |
| X3 | All valids are 0 during reset and in the first cycle after it. |
| X4 | A write has exactly `AWLEN` + 1 data beats, and `WLAST` marks the last one. |
| X5 | A burst does not cross a 4 KiB boundary. WRAP bursts have 2, 4, 8 or 16 beats and an address aligned to the beat. |
| X6 | At most one read per ID and one write are outstanding. |
| X7 | `SLVERR` and `DECERR` are errors, `OKAY` and `EXOKAY` are not. |

Transactions:

| Purpose | Channel | ID | Burst | Size and address | `AxCACHE` | `AxPROT` |
|---|---|---|---|---|---|---|
| Instruction line | AR | 0 | WRAP, `LINE_WORDS` beats, first the word asked for | 4 bytes | 1111, write-back | 101 |
| Uncached fetch | AR | 0 | INCR, 1 beat | 4 bytes | 0000, device | 101 |
| Data line | AR | 1 | WRAP, `LINE_WORDS` beats, first the word asked for | 4 bytes | 1111 | 001 |
| Uncached load | AR | 1 | INCR, 1 beat | those of the access, to the byte | 0000 | 001 |
| Dirty line | AW | 1 | INCR, `LINE_WORDS` beats from the start of the line | 4 bytes | 1111 | 001 |
| Uncached store | AW | 1 | INCR, 1 beat, `WSTRB` = the lanes of the store | those of the access, to the byte | 0000 | 001 |

AXI does not order reads against writes. Where the order matters, a cache waits for the write
response before it sends the read address (section 5).

One thing departs from the text of AXI4: a manager must not read ahead from Device memory, and an uncached fetch carries that attribute although it is speculative.
The attribute keeps such a fetch from being merged or cached on the way. The limit in section 1 on code next to registers is there for this reason.

## 3. Errors

- An error on the word the core asked for is reported with that word, so the access fault is
  precise, as without caches.
- A line with an error on any beat is not kept. A store whose line cannot be read gets an error
  response, also if the error was on another word of the line: nothing is ever stored silently
  into nowhere. For a fault to depend only on the word, a region that answers with errors has to
  begin and end at a line boundary.
- A write-back that fails cannot be precise: the store that caused it has long retired. It sets
  the output `wb_err_o`, which stays 1 until reset. That is a failing memory, or a program that stored
  to memory that can only be read: without caches such a store is a precise access fault, here it is
  not. So the cached half should hold nothing but RAM.
- If the instruction cache waits for that very line (clean, section 4), the fetch gets the error,
  also if the write failed before the data cache came to the clean. A line that was written because of a
  clean stays in the data cache and stays dirty, so nothing is lost: every later fetch of the line tries the write
  again and gets the error again until it succeeds.
- A victim whose write fails is lost, because its place has been given to another line. A load or store that waits for
  its write to end, and every access that comes afterwards, gets what memory holds, without an error. `wb_err_o` is the only sign, so a
  system has to treat it as fatal, for example with a reset.
- An uncached store waits for its response and is precise.

## 4. Code and data stay consistent without a signal from the core

The core executes FENCE.I by throwing away what it has fetched and fetching again. It has no output
that says so, and `rtl/` must not change. So the caches guarantee more than RISC-V asks for:

> **C1.** A line that is valid in the instruction cache, or that it is reading from memory and may still
> serve fetches from, is neither dirty in the data cache nor on its way from there to memory.

C1 needs two messages, and only these two:

- **inv** (data cache to instruction cache), before a store makes a clean line dirty. The instruction
  cache drops the line. If it is reading that very line from memory, it marks the read as *stale*:
  the line is not kept, and nobody is served from it any more.
- **clean** (instruction cache to data cache), before the instruction cache reads a line from
  memory. If the line is dirty in the data cache, or on its way to memory, the data cache answers
  only after the memory has confirmed the write.

Why that is enough for FENCE.I: every older store has got its response before FENCE.I commits, and
fetches made before that are thrown away by the core. A fetch after it is a hit, or is served from a
line that is just coming in, or is a miss, which reads memory after the clean. In the first two cases
C1 says that no store has touched the line since it was read, in the third the memory is up to date.

The instruction cache answers inv in two cycles whatever it is doing, also while it waits for a
clean. The data cache may take long for a clean. So a wait of one for the other can never become a
circle.

A clean goes through the same stage of the data cache as loads and stores, one after the other. That
keeps the argument short: a store and a clean never overlap. The price is that an instruction miss
waits for a data miss that came first (section 9 has the measured cost).

What this does not do: other bus masters. A device sees what is in memory, not what is in the
cache, and there is no instruction to write a line back. Buffers shared with a device belong into
the uncached half.

## 5. Data cache

One stage: a request is taken in cycle c (tag and data memories are read at its end) and compared in
c + 1, in register S1. Requests come from the core and, with priority, from the instruction cache
(clean). Ready depends on registers only: the core has at most one request outstanding, so while S1
holds one that is not answered nothing can be presented, and ready need not wait for the comparison.

| State | What happens |
|---|---|
| LOOKUP | S1 is compared. Load hit: answer. Store hit on a dirty line: write, answer. Store hit on a clean line: send inv, PROBE. Miss: choose the way, for a store send inv, MISS. Uncached: MISS. Clean: answer if the line is neither dirty here nor in the write unit, MISS if it is dirty, WAIT if it is in the write unit. |
| PROBE | Waits for the answer to inv. In that cycle: write, set dirty, answer the core. |
| MISS | Waits while the write unit is needed or holds the line that is about to be read. Then hands the dirty victim, or the line to be cleaned, or the uncached store to the write unit, and goes on. |
| REQ | Read address. |
| FILL | Beats are written to the data memory as they come. A load is answered with the first beat, which is its word; the bytes of a store replace those of the first beat. With the last beat the line becomes valid, and dirty if S1 is a store, unless a beat had an error; a store is answered. |
| WAIT | Waits until the write unit has the response, for a clean and for an uncached store. A cleaned line is marked clean only here, if the write was good. |

- **Bypass.** The memories have one read and one write port. A read of the word that is written at
  the same edge returns the new bytes (`rvp_cache_ram`).
- **Victim.** The way chosen is an invalid one, otherwise the least recently used one. A dirty victim
  is copied to the write unit, one word per cycle, while the read of the new line is already on its
  way. The copy goes in the same order as the beats come, from the word asked for around the line,
  and starts earlier, so a beat never overwrites a word that has not been copied.
- **The write unit** holds one line. A second dirty victim waits for it. A miss on the line it holds
  waits for the write response.
- **Early answer.** After a load that missed has got its word the core goes on, but its next load or
  store waits until the line is complete. The instruction cache does better (section 6); section 9 says
  what that would bring here.

## 6. Instruction cache

The same stage S1, without dirty lines, and with one addition: while a line comes in, the next
fetches are served from it. Sequential code runs on as fast as the beats arrive.

| State | What happens |
|---|---|
| LOOKUP | S1 is compared. Hit: answer. Miss: choose the way, CLEAN. Uncached: REQ. |
| CLEAN | `clean` to the data cache, until its answer. If the line could not be written to memory, S1 gets an error. |
| REQ | Read address. For a line this takes one cycle, because the data cache has no read of its own waiting. |
| FILL | Beats are written to the data memory. S1 is served if it is on this line and the read is not stale: from the data memory if its word had arrived when S1 was taken, otherwise from the beat with its word. Others wait. After the last beat the line becomes valid unless a beat had an error or the read is stale. |
| REPLAY | Reads the memories again if S1 was not served. |

inv takes the read port of the tag memory for one cycle, in which no fetch is taken, and compares in
the next one. It also compares with the line that is being read.

## 7. Modules

| File | Contents |
|---|---|
| `cache/rtl/rvp_cache_ram.sv` | One read and one write port, byte enables, new data on a read of the word being written |
| `cache/rtl/rvp_icache.sv` | Section 6 |
| `cache/rtl/rvp_dcache.sv` | Section 5 |
| `cache/rtl/rvp_axi_rd.sv` | One read-address register for both caches, the data cache first; registers the beats and sorts them by ID |
| `cache/rtl/rvp_axi_wr.sv` | The write unit: line buffer, AW, W, B |
| `cache/rtl/rvp_cache_sys.sv` | The caches and the bus units |
| `cache/rtl/rvp_cached_top.sv` | `rvp_full_top` and `rvp_cache_sys` |

The coding rules of [spec.md](spec.md) section 7 apply. Valid, dirty and replacement bits are flops
with reset; tags and data are memories without.

## 8. How it is checked

`make cache` runs everything in this section but two things: the faults put into the RTL for the simulations (`make cache-faults`, about an hour) and the list of combinational paths
(`make paths`). `make cache-quick` is a short form and runs on every push.

| Check | What it does |
|---|---|
| Lint | Verilator with all warnings in six shapes (sizes, one or two ways, lines of 2 to 16 words) and three builds, Icarus Verilog in the same shapes; six illegal shapes that must be refused |
| Caches alone | Random fetches, loads and stores on `rvp_cache_sys` (`cache/tb/cache_tb.sv`), dense in a few addresses so that lines leave the caches all the time. Copies of these lines that differ in one address bit have memory of their own. Now and then the reset comes back at any moment. Every load is compared with a model of memory, every fetch with the values that its word had between the request and the answer. |
| Programs | riscv-tests, the directed tests and compiled programs on `rvp_cached_top` (`cache/tb/tb_cached.sv`), every instruction compared with Spike. Three tests of CSRs in which the specification differs from Spike by design run without it and check themselves. |
| Random programs | The generator of [verification.md](verification.md) with interrupts and with programs that change their own code, in every shape and with three bus timings. One more run in each shape has its first dirty line refused by memory, and the pin `wb_err_o` has to say so. |
| Cycles and parameters | Two programs have to take exactly the cycles recorded in [speed.txt](../results/cache/speed.txt). The top module without parameters has the default shape, and the timer test runs with another `RESET_PC` and `TIMER_BASE`. |
| Proofs | `scripts/cache_props.py`: the properties below, by induction, on `rvp_cache_sys` in small shapes |

Four checkers run with all the simulations; the first and the third are in the proofs as well:

- `cache/tb/axi_checker.sv` has the bus rules X1 and X3 to X6 as assertions.
- `cache/tb/once_checker.sv` compares the bus with what the core asked for: every uncached access exactly
  once, with its own address, size, lanes and data, and no single beat for a cached one.
- `tb/bus_checker.sv` checks the core side, as in the tests of the core.
- `cache/tb/cache_monitor.svh` looks into the caches: rule C1 for every line, clean lines equal to memory, no line
  in two ways, and the right way replaced. A line may leave a cache only as the victim or by an inv, and one that has come in has to stay. Every answer has to come in the cycle that sections 1, 5 and 6 promise, nothing may
  wait without a reason, and inv and clean may come only for a request that waits. It looks at all lines in every cycle when the caches run alone and in the
  programs on the small caches, in every 11th cycle of the random programs, every 50th of the other programs, every 997th of the
  long ones, and once at the end. It also counts 30 situations that are easy to miss, such as an inv in the
  cycle of the last beat of the same line; the run on the caches alone fails if one of them never happened in one of the shapes.

When a program ends, memory and the dirty lines together must hold exactly what the program stored.

The model of the bus memory (`cache/tb/axi_mem.sv`) has a fixed latency or a random one. The random one
mixes the beats of both IDs, writes a burst beat by beat or as a whole with the response, stalls every channel on its own, samples read data late or early, and answers
good accesses with `OKAY` or `EXOKAY` (X7). For stretches of time its readies wait for the valids, that of the write address
also for the write data, so a cache whose valid waits for one of these readies stops for ever. That a read address does not wait for the write address, and write data not for theirs, is a rule of the monitor. `scripts/comb_paths.py` lists every combinational
path of the synthesised netlist from an input to an output: the caches have none.

In some runs on the caches alone the memory refuses one line in sixteen. What each fetch has to get then follows from
the bus and from what the fetch waits for, not from the answer of the data cache, and `wb_err_o` is compared with the bus in every cycle.

**What is proven.** The requests of the core and the answers of the bus are free, as long as they keep the rules of
their protocols. Both caches have two sets, with one or two ways and lines of two or four words. In each of these
four shapes the following holds without a limit on the depth ([props.txt](../results/cache/props.txt)):

- The bus rules X1 and X3 to X6, and on the core side one answer for each request, never in the cycle of the request, none in
  reset. Every uncached access reaches the bus exactly once and unchanged.
- Rule C1 for any line, and no line in two ways.
- For any word: a load without an error returns the last store, byte by byte. A fetch without an error returns a value that the word had
  between request and answer, and the last stored one if no store to the word was waiting for its answer at the request or came after it. That is what FENCE.I needs.
- The error of a load or store is exactly the one of its beat, line or response. A fetch that waits for the write of its line
  gets the error if the write fails.
- Every request is answered. If an address or write data wait for at most one cycle, and a read beat or a write response for at most two,
  a load or store takes at most 56 cycles and a fetch at most 486. The bounds are not tight. The proof also needs
  that the core makes at most three data accesses while one fetch waits, which is proven on the core.

What the proofs do not show: the default shape, with its 64 sets and lines of 8 words, is only simulated. The proof of the values has one reset at the start,
the others allow a reset at any time. About the words of a victim that memory refused nothing is claimed.

**Can the checks fail?** 27 faults put into the RTL are all found by the property meant for them
([props_mutants.txt](../results/cache/props_mutants.txt)). 100 faults were given to the simulations
([faults.txt](../results/cache/faults.txt)): 97 are found, 90 of them already by the caches alone and 2 only by the runs for cycles and parameters. One of them, a data cache with the wrong number of ways, is found only because the testbench does not build with it.
The other three change nothing that the caches do. In both campaigns the two real bugs of the data cache are among the faults ([bugs.md](bugs.md), entries 20 and 21).
37 of the faults go back to reviewers who looked for what the checks do not see (entries 24 and 25).

## 9. What it brings and what it costs

`make cache-bench` measures this section again and writes [speed.txt](../results/cache/speed.txt) and
[shapes.txt](../results/cache/shapes.txt). Everything is simulated.

The comparison is with the core alone on a slow memory, and it favours the core alone: each of its two
ports has a memory of its own that takes a new request in every cycle and has no bus in front of it. The
latency is the number of cycles from the address on the bus to the first word. The caches are the default
ones, 4 KiB each, and start empty.

| CoreMark, tuned options | latency 1 | 5 | 10 | 20 | 50 | 100 |
|---|---|---|---|---|---|---|
| Without caches, million cycles | 1.19 | 2.85 | 5.00 | 9.28 | 22.13 | 43.55 |
| With caches | 1.21 | 1.22 | 1.24 | 1.26 | 1.33 | 1.45 |
| Faster by | 0.98 | 2.32 | 4.04 | 7.36 | 16.6 | 29.9 |
| CoreMark/MHz with caches | 2.47 | 2.45 | 2.43 | 2.38 | 2.25 | 2.06 |

- **With a memory that answers in one cycle the caches only cost.** CoreMark loses 1.7 %, and `memcpy`,
  which touches every word once or twice, takes twice as long. The caches are for memories from about five cycles on.
- **They do not help every program alike.** At a latency of 20 Dhrystone is within 0.7 % of one-cycle memory, because
  all of it fits. `rsort` works on more data than the cache holds, misses 47 times in 1,000 instructions, and
  takes 2.4 times as long as with one-cycle memory, still 3.8 times faster than without caches.
- **Where the cycles go.** In CoreMark a fetch waits in 5.2 % of the cycles at a latency of 20, data in 0.1 %. The clean
  request before each instruction miss, the price of the coherence rule, costs 0.4 % of the cycles.
- **What was left out.** A request that waits for the rest of a line whose first word has already been delivered costs 11.7 %
  of the cycles in `memcpy`, 4.2 % in `rsort` and nothing that shows in CoreMark. That is the most that
  serving loads from a line under way could bring, and it was not worth another case in the data cache.
- **Shape.** Doubling both caches to 8 KiB takes 3.5 % off CoreMark. One way instead of two costs 3 % on CoreMark and
  49 % on `qsort`, where two streams fall on the same line numbers. Lines of 64 bytes are
  better than 32 for most programs, but `rsort`, which writes to many places in turn, gets 10 % slower.

**Size and clock on an FPGA.** Vivado places and routes `rvp_cached_top` for the Artix-7 of the FPGA system, alone and without pins
([fpga.txt](../results/cache/fpga.txt); `bash scripts/cache.sh fpga --save`, needs Vivado). It has not run on a board.

| | LUTs | Flops | 18 Kbit block RAMs |
|---|---|---|---|
| Core and timer | 3,075 | 2,092 | 0 |
| Caches and AXI4 port | 1,772 | 1,256 | 6 |
| Together | 4,845 | 3,348 | 6 |

It meets 102.5 MHz with 0.047 ns to spare. At 105 MHz Vivado 2025.2.1 crashed both times it was tried, so there is no result for that clock. The FPGA system without
caches reaches 107.5 MHz, with block RAM next to the core and no bus. The slowest paths begin at the tags of the data cache at some clocks and in the
core at others, so neither of them is the limit alone.

One change came out of a trial build that missed 100 MHz by 0.3 ns: the tag comparison decided whether the next address for the memories of the data cache came from the core or from
a clean. It need not, because while a clean waits no request of the core is taken anyway.
