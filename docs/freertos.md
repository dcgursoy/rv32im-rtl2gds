# FreeRTOS on the core

FreeRTOS V11.3.3 runs on `rvp_full_top` as it is: no change to the RTL, and none to the kernel or to its
official RISC-V port. **In simulation only**; the FPGA system has not run on a board yet.

Two programs, both compared with Spike instruction by instruction on `rvp_full_top`:

| | What it is | Result |
|---|---|---|
| [`kernel_test.c`](../sw/freertos/kernel_test.c) | Written for this core: 21 checks aimed at the places where the port, the traps and the timer meet, and measurements | passes with ticks of 2,000 to 50,000 cycles and with four kinds of memory timing; also on the [FPGA system](../fpga/README.md) with the tick of 107.5 MHz, in simulation and there without Spike |
| [`standard_tasks.c`](../sw/freertos/standard_tasks.c) | 24 modules of the standard test tasks of the FreeRTOS distribution, unmodified, all at the same time: 77 tasks, with those of the kernel and the one that asks the modules | all 24 modules report progress and no error, three times, 3,000 ticks apart |

Ten runs with different tick lengths and memory timings: 221.9 million instructions and 34,889 interrupts, and no difference from Spike ([`lockstep.txt`](../results/freertos/lockstep.txt)).
Running it found no fault in the core.

`make freertos` runs everything and writes [`results/freertos/`](../results/freertos); CI runs the kernel test once
(`make freertos-quick`). The kernel and the test tasks are pinned in [`scripts/versions.env`](../scripts/versions.env).

## What the port needs from the core

| The port uses | On this core |
|---|---|
| Machine timer interrupt for the tick, `mtime` and `mtimecmp` | The timer block at `0x0200_0000` (spec section 5.13). `mtime` counts clock cycles, so `configCPU_CLOCK_HZ` is the clock itself |
| `ECALL` for a task that gives the processor away | Exception 11. The port adds 4 to `mepc` |
| `mstatus.MIE` for critical sections, `MPIE` and `MRET` to go back into a task | Spec section 5.12. The port saves 31 words for a task: 28 registers, `mstatus`, `mepc` and the nesting depth of its critical sections |
| `mscratch`, vectored traps, external interrupts, FENCE | Not used. The port sets the enable bit of the external interrupt, whose pin is low here |

The program has to do one thing itself: write the address of the kernel's trap handler to `mtvec` before the scheduler starts.

## What the kernel test checks

- **Registers.** Tasks keep a value of their own in each register the compiler can use and check them all: two while the tick
  switches between them at arbitrary instructions, and three around their own `ECALL`.
- **Critical sections.** Two tasks of the same priority increment one counter in several steps. Without protection updates get lost, and the
  test asks for that too, so it knows that the case occurs; inside critical sections none may be missing. A critical section longer than three ticks delays them
  and loses none. A task that gives the processor away inside one finds interrupts off when it returns, while the other task had them on.
- **Interrupts.** The tick and a software interrupt, which a task raises at 60 moments around the tick, one cycle apart: right after the tick was served, while the core takes it, and before it. Then the tick at 700 distances, one cycle apart, from a yield, and
  at the same 700 from a semaphore that wakes a higher priority. Up to the next task the two take 231 and 436 cycles, so with one-cycle memories the tick comes in every cycle of the way into the kernel,
  through it and out (with ticks above 20,000 cycles only every seventh distance, to keep the run short). Interrupts run on their own stack. The low word of `mtime` overflows during the run.
- **Kernel services.** Full and empty queues, order of priority inheritance, software timers, deleted tasks whose memory comes back, and an illegal instruction that the
  application handles.

## Can it fail?

[`faults.txt`](../results/freertos/faults.txt): 33 faults, one at a time, 12 in the port and 21 in the core and its timer, each in a run of the
kernel test. The standard tasks were not run with faults.

- 23 are noticed by the kernel test alone: a check fails, an exception comes that nobody expects, or the run never ends.
- 6 faults of the core change something that the kernel test does not look at, for example which of two waiting interrupts comes first, or whether an interrupt has to wait a few
  cycles longer. The comparison with Spike or the test bench finds them.
- 4 show in neither. Two are in FENCE.I, which neither program contains. One makes the timer interrupt a single cycle late. One lets the low word of `mtime` count on
  while the high word is written; the test writes the low word right behind it, so the difference is gone. The formal properties of the core find all four.

A draft of the test, before the first commit, did not notice four faults that this one does: in the port the nesting depth or `mstatus` not restored, in the core the interrupt enable bit after a trap
and after an MRET. A review then found that the tick met each path only at every second distance, and that one check passed even without the yield that it is about. Both are corrected.

## What it costs

Cycles with a memory that answers in the next cycle, measured by the program ([`lockstep.txt`](../results/freertos/lockstep.txt)):

| | Cycles | At 107.5 MHz |
|---|---|---|
| A task gives the processor away, up to the next task | 231 | 2.1 µs |
| A task gives a semaphore, up to the task of higher priority that waits for it | 436 | 4.1 µs |
| Tick that wakes no task, with the hook of the test | 236 to 240 | 2.2 µs |
| Tick, from one task to the task it wakes | 415 to 423 | 3.9 µs |
| Software interrupt, from the store to the woken task | 389 | 3.6 µs |

A switch saves 31 words and restores 31, and a load or store takes one cycle here. So 62 of the 231 cycles are the loads and stores of the context; the others are the instructions that
read and write `mstatus` and `mepc`, the trap entry, the kernel's choice of the next
task with its check of the stack, and the way back. If the software interrupt meets the tick, both are served first and the task waits for up to 629 cycles.

## Limits

- Simulated, with short ticks: 2,000 to 50,000 cycles instead of the 107,500 that 1 ms takes at 107.5 MHz. This makes interrupts more frequent per instruction, which is
  what the test is after. On the FPGA system the kernel test runs with the real 1 ms; there the program judges itself, without Spike.
- The kernel test needs a tick of at least six task switches, or the interrupts take the time that the tasks need. It measures the switch first and ends with an error if the tick is
  shorter: below about 1,400 cycles with one-cycle memories, 3,000 with random wait states, 23,000 with the slow memory.
- The comparison with Spike takes the time from the core: interrupts are injected where the core took them, and reads of `mtime` and `mcycle` are copied. How many cycles the core needs from
  the request to the handler is checked by the test bench, for every interrupt, with one-cycle memories. Whether the request comes at the right time is checked by the program, to a
  quarter of a tick over the whole run; that it comes in the right cycle is proven for the timer (group `timer` in [formal.md](formal.md)).
- The tick and the length of a round were chosen so that every standard module gets through its tests at least once in each round. With less time some
  report no progress: `MessageBufferDemo` needs up to 24 million cycles for its first pass, and with random wait states and 20,011 cycles in a tick it had not finished after 2,500 ticks and had after 5,000.
  At 3,000 cycles in a tick `StreamBufferDemo` reports the same, and keeps the verdict: one of its sender tasks had not finished a pass by the first question. None of its checks of the
  data failed there. At 2,000 cycles more modules fail, because the interrupts and the tasks they wake take most of a tick. Spike agreed with every instruction of these runs.
  They were single trials, and their output is not among the results.
- The standard tasks judge themselves. Some show an error or a stall only at a later question, so one in the last round can stay unseen. Two checks are blind
  to a later stall altogether: `StreamBufferInterrupt` after its first string, and the counting semaphore in `IntSemTest`.
- Not run: `IntQueue`, whose point is nested interrupts, `MessageBufferAMP`, which plays two cores and needs a changed configuration, `flop` for floating-point registers, and the modules for co-routines, serial ports and
  LEDs. The port does not nest interrupts: one waits until the handler of the other is done.
