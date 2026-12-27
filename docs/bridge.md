# Serial-memory bridge of the TINY system

The design behind section 10.2 of `docs/spec.md`: how `rvp_tiny_sys` serves the core's two memory
interfaces from one QSPI port. RTL: `rtl/rvp_qspi_bridge.sv` (the bridge) and `rtl/rvp_tiny_sys.sv`
(core, bridge, timer, GPIO, address decode, synchronisers). Section 12 lists the data-sheet facts
the design rests on and what could not be confirmed, section 13 what was run to check it.

## 1. Structure and the split between bridge and wrapper

The address decode sits in the wrapper `rvp_tiny_sys`, not in the bridge, as the timer decode
sits in `rvp_full_top`. Reasons:

- The bridge then sees only requests a serial memory serves. It never produces an error
  response, so it needs no error flops and no path for them.
- Timer, GPIO and error answers do not touch the serial port. Decoded outside, they neither
  wait for it nor close an open flash read.
- All three answering blocks (bridge, timer, local answers) respond exactly one cycle after the
  transfer of the request. Responses of one interface therefore keep request order whichever
  block answers, and two blocks never answer in the same cycle. No ordering logic is needed.

`rvp_tiny_sys` is the module the Tiny Tapeout wrapper instantiates:

| Port | Dir | Meaning |
|---|---|---|
| `clk_i` | in | clock |
| `rst_ni` | in | reset pad (`rst_n`), asynchronous |
| `rst_sync_no` | out | the synchronised reset, for the testbench |
| `ui_in_i[7:0]` | in | GPIO inputs, each through a two-flop synchroniser. Bit 7 is also the read-sample option (section 6), bit 6 the external interrupt of the core |
| `uo_out_o[7:0]` | out | GPIO outputs (a register) |
| `uio_in_i`, `uio_out_o`, `uio_oe_o` `[7:0]` | | the memory Pmod, section 2 |
| RVFI ports | out | with `RVP_RVFI`, as on `rvp_full_top` |

Parameters: `FETCH_DEPTH` (1 or 2), `RF_RESET`, `TIMER_BASE`, `CLK_HZ`, `STARTUP_CYCLES`.
`RV32E` = 1, `EXT_M` = 0 and `RESET_PC` = 0 are fixed inside.

Address decode in the wrapper (the map of section 10.2):

| Region | Decode | Instruction side | Data side |
|---|---|---|---|
| Flash | `addr[31:24] == 0` | bridge | read: bridge. Write: error |
| RAM | `addr[31:23] == 0000_0001_0` | error | bridge |
| Timer | `addr[31:16] == TIMER_BASE[31:16]` | error | `rvp_timer` |
| GPIO | `addr[31:3] == 0x0300_0000 >> 3` | error | local: bit 2 clear the output register, bit 2 set the synchronised inputs |
| other | | error | error |

- An error, a GPIO access and a timer access are accepted in the cycle they are presented and
  answered in the next. `req_ready` of both interfaces is 0 while `req_valid` is 0 (P3 allows
  the dependence), so it is 0 in reset (P8).
- GPIO: a write to `0x0300_0000` with `strb[0]` loads the eight outputs from `wdata[7:0]`; a
  read returns them in bits 7:0. A read of `0x0300_0004` returns the synchronised inputs as
  they are in the response cycle. A write to `0x0300_0004` is accepted and does nothing. Bits
  31:8 read 0. The GPIO outputs reset to 0.
- `0x0180_0000` to `0x01FF_FFFF` (where other projects map the second RAM) is an error.

## 2. Pins

| `uio` | Signal | Direction after reset |
|---|---|---|
| 0 | CS0, flash, active low | output |
| 1 | SD0 (MOSI, IO0) | both |
| 2 | SD1 (MISO, IO1) | both |
| 3 | SCK | output |
| 4 | SD2 (IO2; `/WP` of a flash without quad enable) | both |
| 5 | SD3 (IO3; `/HOLD` of a flash without quad enable) | both |
| 6 | CS1, RAM A, active low | output |
| 7 | CS2, RAM B, active low | output |

- Every `uio_out` bit and every `uio_oe` bit is the output of a flop: eight output flops and
  four enable flops (one for CS0, CS1, CS2 and SCK together, one each for SD0 and SD1, one for
  SD2 and SD3 together).
- **Reset.** The four enable flops reset to 0, asynchronously, from the reset of the two-flop
  synchroniser, whose own flops are cleared by the pad. All eight pins are therefore released
  as soon as `rst_n` goes low, without a clock, and stay released while it is low. The chip
  selects are then held high by the Pmod's pull-ups (section 12). In the first cycle after
  reset nothing is driven; from the second cycle on CS0, CS1, CS2 (high) and SCK (low) are
  driven for good, and from the third cycle on the data lines.
- RAM B is never used after start-up. CS2 is driven high.
- The data lines are driven by the bridge whenever no memory drives them and no turnaround is
  in progress: high while idle, low during the start-up waits. They float only in the turnaround
  cycles named in section 4.

## 3. Bridge interface

```
module rvp_qspi_bridge #(
  parameter int unsigned CLK_HZ         = 25_000_000,  // highest clock frequency intended
  parameter int unsigned STARTUP_CYCLES = 0            // 0: 150 us at CLK_HZ; else as given
) (
  input  clk_i, rst_ni,
  input  cfg_late_i,                       // read-sample option
  // instruction side: reads of the flash
  input  i_req_valid_i,  output i_req_ready_o,  input [23:2] i_req_addr_i,  output i_rsp_valid_o,
  // data side: flash reads, RAM A reads and writes
  input  d_req_valid_i,  output d_req_ready_o,  input d_req_ram_i,  input [23:0] d_req_addr_i,
  input  d_req_we_i,     input [3:0] d_req_strb_i,  input [31:0] d_req_wdata_i,
  output d_rsp_valid_o,
  output [31:0] rsp_rdata_o,               // response data of both sides
  input  [7:0] uio_in_i,  output [7:0] uio_out_o,  output [7:0] uio_oe_o
);
```

Both sides follow section 4.2 with these particulars:

- **Late transfer.** A request is transferred (`req_ready` = 1) in the last cycle of its serial
  transaction, and the response follows in the next cycle. Until the transfer, rule P2 makes
  the core hold the address, the strobes and the write data, so the bridge stores none of
  them. It uses them throughout the transaction; a master that breaks P2 gets a wrong
  transaction.
- At most one response per side is owed at any time, so order is trivial. With `FETCH_DEPTH` =
  2 the core presents the next fetch one cycle after a transfer and holds it until the bridge
  serves it. A fetch is never abandoned: the bridge finishes every transaction it starts
  (P2, P4), and it cannot refuse the response because the transfer is the last thing that
  happens.
- `req_ready` of each side is a function of the bridge's flops only. `rsp_valid` and
  `rsp_rdata` are flops (P9). `rsp_valid` is the registered transfer.
- `rsp_rdata_o` is one register for both sides. It is meaningful in the cycle of a
  `rsp_valid`. The two sides never respond in the same cycle.
- A data read returns the whole word at `addr[31:2]`. A data write stores the bytes named by
  `strb`, which must be one byte, an aligned half or the whole word (what the core produces);
  the first byte written is at `addr[1:0]`.
- `d_req_we_i` with `d_req_ram_i` = 0 must not occur (the wrapper answers a flash write with
  an error itself). If it did, the request would be served as a read.

## 4. Serial sequences

SCK is `clk_i` divided by two, idle low (SPI mode 0). One *slot* is one SCK cycle, two clock
cycles: SCK low with the bit on the lines, then SCK high. The memory samples on the rising
edge in the middle of the slot. Bytes are sent most significant bit first; in quad phases the
high half of a byte first, bit 3 of a half on SD3.

In single-bit phases SD0 carries the bit and SD1, SD2, SD3 are driven high. SD2 and SD3 stay
driven high for the whole of a single-bit flash transaction, including its read data, because
they are `/WP` and `/HOLD` of a flash whose quad-enable bit is clear, and the Pmod has no
pull-ups on them.

| Transaction | CS | Command, single-bit | Address | Before data | Data |
|---|---|---|---|---|---|
| Flash read, quad | CS0 | `EBh`, 8 slots | 6 slots quad, A23..A0 | 2 slots quad driven `F`,`F` (mode byte `FFh`), then 4 slots released | quad in, 2 slots a byte, open-ended |
| Flash read, single | CS0 | `03h`, 8 slots | 24 slots on SD0 | none | SD1 in, 8 slots a byte, open-ended |
| RAM read | CS1 | `EBh`, 8 slots | 6 slots quad | 6 slots released (wait cycles) | quad in, 8 slots (4 bytes) |
| RAM write | CS1 | `38h`, 8 slots | 6 slots quad | none | quad out, 2, 4 or 8 slots (1, 2, 4 bytes) |

- Address of a read: `{addr[23:2], 00}`. Address of a write: `addr[23:0]`. For the RAM A23 is
  0 (the region is 8 MiB).
- The mode byte `FFh` keeps the flash out of any "continuous read" mode, so every flash read
  starts with a command byte and the bridge leaves no mode behind for the next project.
- **Turnaround.** After the last driven slot the bridge releases the data lines at the SCK
  falling edge. The flash starts to drive four slots later, the RAM six slots later. When a chip
  select goes high, every line a memory has driven stays released for one clock cycle before the
  bridge drives it again. Lines the bridge itself was driving stay driven, so that `/HOLD` of a
  flash in single-bit mode is high while its chip select rises.
- **Read data timing.** A memory changes its outputs on the SCK falling edge. The first data
  bit is launched by the falling edge that ends the last slot before the data. For each
  further bit the bridge issues one SCK pulse. After the last bit of a flash read SCK stays low:
  no bit is requested that is not used, which is what allows the read to be continued later. A
  RAM read gets one more pulse, the 28th of its frame, which completes its last byte: the data
  sheet shows no read that ends inside one. The response does not wait for it.
- Bytes arrive lowest address first and are put into lanes 0, 1, 2, 3 in that order.

Chip-select timing, in clock cycles (T):

| Rule | Value |
|---|---|
| CS falls with SCK low, together with the first command bit; first SCK rising edge after | 1 T |
| CS rises after the last SCK rising edge of a write or command-only frame | 2 T |
| CS rises after the last SCK falling edge of a read | 1 T or more |
| SCK is low in the cycle before and after every chip-select edge | always |
| Any chip select high for at least | 2 T (80 ns at 25 MHz) |
| CS1 low in a RAM read | 57 T |
| CS1 low in a RAM write of 4, 2, 1 bytes | 45 T, 37 T, 33 T |
| CS0 low in an open flash read | unlimited |

**Maximum RAM chip-select low time.** The RAM allows at most 8 us (standard grade; section
12). A RAM transaction is a fixed sequence with no wait state: once it starts, the state
machine advances every clock cycle whatever the core does, and nothing can stretch it. The
longest is 57 T, so the clock period must be at most 140 ns: **the clock must be at least 7.2
MHz** (19 MHz for the 3 us of the extended-temperature grade). The 2 T minimum high time
needs a clock of at most 40 MHz for the flash's 50 ns figure, which applies after a write
command; the bridge sends none. Neither limit is checked by hardware. The 57 T, the 2 T and the
number of SCK pulses of a RAM frame are assertions (`tb/bridge_pin_props.sv`), proven for runs
of any length.

## 5. States

Flops of the bridge:

| Register | Bits | Meaning |
|---|---|---|
| `st_q` | 4 | state, below |
| `op_q` | 4 | what the running transaction is: start-up frame 0 to 9, 10 instruction read, 11 data access |
| `cnt_q` | 5 | slot within the segment |
| `strm_q` | 22 | start-up: wait counter. In a transaction: its word address. With a flash read open: word address of the next word of that read |
| `sh_q` | 32 | read shift register and response data |
| `quad_q` | 1 | flash quad-enable bit as read at start-up |
| `late_q` | 1 | read-sample option |
| pads | 12 | SCK, SD0..3, CS0..2, four output enables |
| `i_rsp_valid_q`, `d_rsp_valid_q` | 2 | |

83 flops as written, whatever the start-up wait (up to 4,000,000 cycles). Yosys' default state-machine recoding
would make the 4-bit state one flop per state.
`rvp_tiny_sys` adds 12 flops of its own (8 GPIO outputs, 3 for the local data answers, 1 for
the instruction error), 16 in the eight input synchronisers and 2 in the reset synchroniser.
Bridge, GPIO and decode together: 83 + 12 + 16 = 111.

| State | Pins | Leaves when |
|---|---|---|
| `S_WAIT` | all CS high, SCK low, data lines driven low (released in the cycle in which the chip selects are first driven) | the wait is over |
| `S_IDLE` | all CS high, data lines driven high | a start-up frame is due, or a request is present (data first) |
| `S_PAUSE` | CS0 low, SCK low, flash read open, the flash drives the last bit read | a request is present (data first): continue, or close (to `S_GAP`) |
| `S_CMD` | command slots | 8 slots (2 or 16 in some start-up frames) |
| `S_ADDR` | address slots | 6 or 24 slots |
| `S_DUMMY` | 6 slots, the first two driven for the flash | 6 slots |
| `S_RDATA` | read slots | the last bit is on the lines |
| `S_TAIL` | late sampling only: one more cycle | 1 cycle |
| `S_LAST` | RAM read: SCK high for the pulse that completes the last byte (with late sampling this is `S_TAIL`) | 1 cycle |
| `S_CLOSE` | RAM read: SCK low, CS1 still low | 1 cycle, to `S_GAP` |
| `S_WDATA` | write slots | 2, 4 or 8 slots |
| `S_END` | SCK low, CS still low (after a write or a command-only frame, and after the status read) | 1 cycle |
| `S_GAP` | all CS high, the lines a memory drove released | 1 cycle, to `S_IDLE`; behind the wake-up frame of the start-up to `S_WAIT` |

The pad flops are loaded from functions of the *next* state, so the pins show a state in the
cycle the state register does.

## 6. SCK and the read-sample option

SCK is a flop that toggles every clock cycle inside a transaction; SCK is never faster than
`clk_i` / 2 and there is no other divider. To run the memories slower, lower `clk_i` (down to
the 7 MHz of section 4).

A read bit is launched by a falling SCK edge, that is by a clock edge E of the chip, and
reaches the input pad after output-pad delay, memory clock-to-output time (at most 6 ns for
the flash at 3.0 V to 3.6 V, 5.5 ns for the RAM) and input-pad delay. The pad delays of the shuttle are not
published. The option says at which clock edge the bit is taken into `sh_q`, straight from
the pad (there are no separate input flops):

| `late_q` | Sample edge | Budget for the round trip | Cost |
|---|---|---|---|
| 0 | E + 1 T (the edge at which SCK rises again) | 1 T minus set-up | none |
| 1 | E + 2 T (the edge at which SCK falls again) | 2 T minus set-up; the bit is still valid because the same edge only then launches the next one, which arrives after the round-trip delay | 1 T per read transaction, not per bit |

The option is `cfg_late_i`, taken once, in the last cycle of the first start-up wait. In
`rvp_tiny_sys` it is the synchronised `ui_in[7]`: hold the pin at the wanted value for the
first 150 us after reset. Afterwards the pin is an ordinary GPIO input. With an unknown
round-trip delay D the two settings together cover 0 < D < 2 T; at 25 MHz that is 80 ns, at
20 MHz 100 ns. Hold is not a concern in either setting: a bit changes no earlier than the
round-trip delay after the edge that samples its predecessor.

## 7. Arbitration, continuing and closing a flash read

Requests are looked at only in `S_IDLE` and `S_PAUSE`. A transaction that has started runs to
its end; nothing interrupts it.

1. If a data request is present it is served, whatever the instruction side presents. This is
   the sense in which data has priority.
2. Otherwise an instruction request, if present, is served.

**Open read.** After any flash read, for either side, CS0 stays low, SCK stays low and
`strm_q` holds the word address that follows the word just read (`S_PAUSE`). The next request
decides:

- A flash read (instruction or data) whose word address equals `strm_q` *continues* the read:
  8 more SCK pulses in quad mode, 32 in single-bit mode, no command, no address.
- Any other request the bridge serves (a flash read at another address, any RAM access)
  *closes* the read: CS0 high (`S_GAP`), one cycle idle, then the new transaction. A flash read
  is thus always closed before a RAM access.
- Requests the bridge does not see (timer, GPIO, errors) leave the read open.
- A reset closes it (the pins are released, the pull-up raises CS0).

The flash data sheet sets no limit on how long CS0 may stay low. It does not say what follows the last
address either, so a read is never continued past the end of the part: behind `0x00FF_FFFC` `strm_q` is 0,
and in `S_PAUSE` a value of 0 matches no request (assertion `a_end`).

## 8. Start-up

The memories are on a board that other projects use too. A reset of this chip does not reset them, so they
can be in any mode that the last user left on. The start-up brings them into one known state. Requests presented
earlier simply wait.

| Step | `op_q` | Pins | Purpose |
|---|---|---|---|
| 1 | | all CS high, SCK low, data lines low, for `WAIT_CYCLES` clock cycles | the RAM's 150 us after power-up |
| 2 | 0 | CS1 and CS2 low together: `66h` in quad framing (2 slots, all four lines) | reset enable, for a RAM left in QPI mode |
| 3 | 1 | CS1 and CS2 low together: `99h` in quad framing (2 slots) | reset: the RAM is in SPI mode again |
| 4 | 2 | CS1 and CS2 low together: `66h` in SPI framing (8 slots on SD0) | reset enable, for a RAM that was in SPI mode |
| 5 | 3 | CS1 and CS2 low together: `99h` in SPI framing | reset |
| 6 | 4 | CS0 low: 8 slots with all four data lines high | ends the continuous mode of the quad read (`EBh`), in SPI and in QPI mode |
| 7 | 5 | CS0 low: 16 slots with all four data lines high | ends the continuous mode of the dual read (`BBh`) |
| 8 | 6 | CS0 low: 2 slots with all four data lines high | `FFh` in quad framing; ends QPI mode |
| 9 | 7 | CS0 low: `ABh` (8 slots), then the wait of step 1 again | ends power-down; the flash needs 3 us after it |
| 10 | 8 | CS0 low: `35h` (8 slots), then 8 slots reading SD1 | status register 2; bit 1 is the quad-enable bit, kept in `quad_q` |
| 11 | 9 | only with quad enable; CS0 low: `77h` (8 slots), then 8 slots with all four data lines high | ends burst wrap (W4 = 1) |

What the frames 6 to 9 are to a flash in another mode:

| Flash found in | step 6, 8 clocks of ones | step 7, 16 clocks | step 8, 2 clocks | step 9, `ABh` |
|---|---|---|---|---|
| SPI mode | command `FFh`, which does not exist | the same | an incomplete command | nothing to end |
| continuous `EBh`, SPI mode | address and mode byte `FFh`: **ended** | as in SPI mode | | |
| continuous `EBh`, QPI mode | the same: **ended**, still in QPI mode; the flash sends data at once | `FFh` and more clocks | `FFh`: **QPI mode ended** | |
| QPI mode | `FFh` and more clocks | the same | `FFh`: **ended** | |
| continuous `BBh` | two thirds of an address | address and mode bits: **ended**; the flash sends data at once | incomplete command | |
| power-down | not heard | not heard | not heard | **ended** |

- **Two drivers.** In two places the flash starts to send with the falling SCK edge that ends the ones: behind step 6 on
  all four lines, behind step 7 on SD0 and SD1. There the bridge releases these lines with the same edge.
- Burst wrap can be on in each of these modes. It acts on quad reads only, so it is ended last, when the flash understands `77h`.
  A flash without quad enable refuses `77h`, and the bridge reads it with `03h`, which does not wrap.
- None of the frames is a write, an erase or a reset of the flash in any mode. A reset (`66h`, `99h`) would end some of the modes too, but
  its data sheet warns of lost data if an erase or a program is under way.
- `WAIT_CYCLES` = `STARTUP_CYCLES` if that is not 0, else 150 us at `CLK_HZ`, rounded up:
  3750 at the default 25 MHz. `CLK_HZ` must be the highest frequency the clock will have; a
  slower clock only lengthens the wait. Elaboration fails outside 2 to 4,000,000 cycles. The second wait is as long only because the
  counter is there; it needs 3 us, so `STARTUP_CYCLES` must not be shorter than that on a real board.
- Between frames every chip select is high for 2 T, which also covers the 50 ns the RAM needs
  after its reset.
- Both RAMs are reset in the same frames. During a reset frame the RAMs only listen, so two
  selected devices cannot collide.
- Steps 2, 3 and 8 are two-clock frames. A memory in SPI mode sees an incomplete command.
- **Not covered:** a flash that is in power-down and in QPI mode at the same time (it would need `ABh` in quad framing), and one that is busy
  with an erase or a program, or suspended in one, when this chip starts. A power cycle ends them. On a flash without quad enable and with
  its `HOLD/RST` bit set, SD3 is `/RESET`, and the waits of the start-up hold it low; such a setting is not supported.
- If `quad_q` is 0 every flash read uses `03h` (the fall-back). The bridge never writes the
  status register: setting the non-volatile quad-enable bit is left to whoever programs the
  flash. A flash that does not answer (SD1 floating high) reads as quad-enabled.
- With the default wait the first instruction read starts some 7,700 cycles after reset, 308 us at 25 MHz. The start-up is proven
  to take at most two waits and 203 cycles.

## 9. Error responses

The bridge returns none. In `rvp_tiny_sys`: an instruction request outside the flash region, a
data write to the flash region, a data access to an address outside all regions or to a timer
offset without a register gets `rsp_err` = 1 one cycle after it is accepted, without touching
the serial port. Nothing behind the instruction interface has a read side effect (it reaches
the flash only).

## 10. Cycle costs (SCK = clk/2), measured

Clock cycles from the cycle in which the core first presents the request to the cycle of the
response, both included in the count as "response cycle minus presentation cycle". Measured
in simulation; every figure below was the minimum and the maximum over all runs of its kind.
"Late" adds one cycle to every transaction that reads.

| Access | State of the port | Quad | Flash in single-bit mode |
|---|---|---|---|
| Instruction, sequential | flash read open | 17 | 65 |
| Instruction, other address | flash read open (close, command, address) | 58 | 130 |
| Data read, flash, other address | flash read open | 58 | 130 |
| RAM read | flash read open | 58 | 58 |
| RAM write, 4 / 2 / 1 bytes | flash read open | 48 / 40 / 36 | the same |
| Timer, GPIO, error | any | 1 | 1 |

From `S_IDLE` instead of an open read each bridge figure is 2 lower (no close). A request that
arrives while another transaction runs waits for its end first, and after a RAM read two more
cycles.

Composition of the 58: close 2 (`S_PAUSE`, `S_GAP`), decision 1, command 16, address 12,
mode and dummy 12, data 15, response in the next cycle. Of the 17: decision 1, data 16.

Per instruction, as the core sees it:

- Straight-line code: one instruction every 19 cycles with `FETCH_DEPTH` = 1 (the core asks
  for the next word two cycles after a response), every 17 with `FETCH_DEPTH` = 2.
- A load or store costs its own access and then a new flash read for the next fetch: 58 + 58
  for a load, 48 + 58 for a word store, plus the sequential fetch that was in progress.

**Worst case.** Once start-up is over, a data request is transferred within 115 cycles (259 with
single-bit flash reads). An instruction request with at most two data requests served in front of
it is transferred within 180 (396). Both are proven for runs of any length
(`formal/bridge/bridge_props.sv`).

## 11. Rules the design keeps, and where each is checked

| Rule | How |
|---|---|
| P4, P5: one response per transfer, not before the next cycle, none without a transfer | `rsp_valid` is the registered transfer. `bus_checker` in simulation and formal |
| P8: no `req_ready`, no `rsp_valid` in reset | both are decoded from flops that reset to the waiting state |
| P9: responses from registers | by construction |
| In order per interface | at most one response owed per side |
| A fetch once started is finished | no transaction is interrupted |
| No transaction depends on a mode left behind | start-up steps 2 to 11, with the two exceptions named in section 8; every flash read carries a command byte and the mode byte `FFh` |
| Flash read closed before a RAM access | section 7; assertion "CS0 and CS1 never low together" |
| RAM chip select low at most 57 T, whole commands only | fixed sequences; assertions |

## 12. Data-sheet facts

Read on 2026-12-26. "Unconfirmed" means: not found in a source read for this design. The memory
models were later written by a second reader from newer revisions of the flash sheets; what that
settled is at the end of this section, and `tb/models/README.md` has the page references.

**Pmod** (github.com/mole99/qspi-pmod, README and `qspi-pmod.kicad_sch`; tinytapeout.com
/specs/pinouts):

- Pin assignment as in section 2: confirmed by the README table and the Tiny Tapeout pinout
  page.
- Parts in the schematic file: U1 `W25Q128JVSIM`, U2 and U3 `APS6404L-3SQR-SN`. **The
  schematic names the IM variant of the flash**, whose quad-enable bit is 0 from the factory;
  the README of another project (TinyQV) names `W25Q128JVSIQ` for the same Pmod. Which
  variant is on a delivered board is unconfirmed. The bridge works with both (section 8).
- Three 10 k resistors R1 to R3 on the chip-select nets (pull-ups according to the README:
  "a 1k resistor pulls up the chip's /CS" is said of a cut trace; the schematic values are
  10 k; which is right is unconfirmed). No resistor on SD2 or SD3.
- An optional 22 pF capacitor on SCK ("CK" jumper) delays the clock at the Pmod.
- TinyQV's README says its firmware leaves the flash in continuous read mode and the RAMs in
  QPI mode. That is the state another project can leave behind on a shared board.

**RAM**: AP Memory, "APS6404L-3SQR QSPI PSRAM", file `APM SPI 3V PSRAM Datasheet.pdf`,
Rev. 2.7, Jan 05, 2024.

- Section 8, Power-Up Initialization: after VDD is stable "the device will require 150 us and
  user-issued RESET Operation"; during that time CLK low, CE# high, "SI/SO/SIO[3:0] should
  remain LOW"; after the reset a period tRST of 50 ns, then the device is ready.
- Section 9.1 and 9.2: addressed with A[22:0]; page size 1 KiB; default is linear burst;
  a burst may cross a page boundary only up to 84 MHz. A word access never crosses one.
- Section 9.4: powers up in SPI mode.
- Section 9.5, command table. SPI mode: Read `03h` (33 MHz), Fast Read `0Bh` (8 wait cycles),
  Fast Read Quad `EBh` (command serial, address quad, 6 wait cycles, data quad), Write `02h`,
  Quad Write `38h` (command serial, address and data quad, no wait), Enter Quad Mode `35h`,
  Reset Enable `66h`, Reset `99h`. QPI mode: `EBh`, `0Bh`, `02h`/`38h`, Exit Quad Mode `F5h`,
  `66h`, `99h`, all with a two-clock command.
- Section 9.6: every read and write must be ended by CE# high; for the last read bit it
  recommends CE# hold longer than tACLK + tCLK. (The bridge raises CE# 2 T after the last
  rising edge.)
- Section 14: reset is Reset-Enable followed immediately by Reset; figures for SPI and QPI
  framing.
- Section 16.7, Table 10: tCEM (CE# low) max 8 us standard grade, 3 us extended grade; tCPH
  (CE# high between bursts) min 18 ns; tRST min 50 ns; tACLK max 5.5 ns; tHZ max 5.5 ns; tKOH
  min 1.5 ns; CE# set-up 2.5 ns and hold 3 ns to the rising clock edge, data set-up and hold
  2 ns. The table was read from a text extraction that displaced its columns: the values of
  tCEM, tCPH and tRST are unambiguous, the assignment of the small set-up and hold values to
  their rows is **unconfirmed** (the design has 40 ns where they ask for 2 to 3 ns).
- **Unconfirmed**: that a RAM in SPI mode ignores the two-clock frames of steps 2 and 3 (the
  data sheet does not say what an incomplete command does); that the data lines are released
  by the RAM during all six wait cycles (figure 8 could not be read; the bridge does not drive
  them in any wait cycle, so it does not depend on this).

**Flash**: Winbond, "W25Q128JV 3V 128M-bit serial flash memory with Dual/Quad SPI", Revision
I, August 23, 2021 (the data sheet of the IQ/IN/JQ and IM/JM ordering options).

- Section 7.1.4: the Quad Enable bit is S9, bit 1 of Status Register-2; 0 from the factory
  for ordering options IM and JM, fixed at 1 for IQ, IN and JQ.
- Sections 4.2 to 4.4: quad instructions need QE = 1; with QE = 1 `/WP` is IO2 and `/HOLD` is
  IO3; with QE = 0 a low `/HOLD` pauses the device while it is selected.
- Section 8.2.4: `35h` reads Status Register-2 on DO, most significant bit first, from the
  falling edge after the command; usable at any time.
- Section 8.2.6: Read Data `03h`, 24-bit address, data on DO from the falling edge after the
  last address bit, the address increments for as long as the clock continues; up to fR =
  50 MHz (section 9.6).
- Section 8.2.11: Fast Read Quad I/O `EBh`: command on IO0, 24 address bits and M7-0 on four
  lines, "four Dummy clocks are required in SPI mode prior to the data output"; figure 24a:
  "M7-M0 should be set to Fxh".
- Section 9.6: /CS deselect time 10 ns after a read (tSHSL1), 50 ns after erase, program or
  write (tSHSL2); clock low to output valid at most 7 ns; output hold at least 1.5 ns.
- Section 6.4: software reset `66h`, `99h` takes about 30 us. The bridge does not reset the
  flash.
- **Unconfirmed** for the IQ variant: this revision does not describe a continuous-read mode at all (earlier
  parts of the family leave the command byte out after a mode byte of the form `Ax`, and
  TinyQV relies on it). Step 6 of the start-up is written for that behaviour: eight clocks
  with IO0 high give M5-4 = 11 at the place of the mode bits and end the mode before any data
  is driven. On a flash in the normal state step 6 is the byte `FFh`, which the instruction tables of
  section 8.1.2 do not list. The second reading, below, covers the IM variant.

**Settled by the second reading** (W25Q128JV revision M of December 24, 2024, W25Q128JV-DTR
revision D of February 4, 2025, and the same RAM sheet):

- The IM variant does have a continuous-read mode after `EBh`, and its sheet recommends exactly the
  frame of step 6, `FFh` on IO0 for eight clocks, to leave it. The IQ sheet still describes none.
- The small set-up and hold values of the RAM are as listed above.
- Still open in every sheet: what an instruction frame of two clocks does to a part in SPI mode. An
  instruction has eight bits there, so it should do nothing, but that is an inference.
- What ends the other modes, now known from the sheets: QPI mode wants `FFh` or `66h`, `99h` in two clocks each,
  continuous read after `BBh` wants sixteen clocks of ones, power-down only `ABh`, and burst wrap `77h` with W4 = 1. The first
  version of the start-up ended none of these four, and burst wrap was not even listed here until the review found it
  (`docs/bugs.md`, entry 12).

## 13. What was run to check it

| Layer | What it shows | Where |
|---|---|---|
| Lint | the system with both fetch depths, with and without trace port and assertions; an illegal start-up wait stops elaboration | `scripts/lint.sh` |
| Proof, any depth | with free data lines and any requests that keep rules P2 and P8, at most two data requests being transferred while one fetch waits: both core interfaces keep the protocol, each response belongs to its request and carries the word that was on the pins, at most one memory is selected after start-up, every start-up frame is the right command with its number of clocks, every later flash frame is a read with the clocks its words need, a RAM frame has the clocks of its access, the chip selects stay high between frames, CS1 is low for at most 57 cycles, and a request is transferred within the bounds of section 10 | `formal/bridge/bridge_props.sv`, `scripts/props.sh` group `bridge` |
| Reachability | a fetch from an open read, and a fetch, a RAM read and a RAM write with each quad setting are reached, so the proof is not empty | group `bcov` |
| Seeded faults | ten changes to the bridge, each found by the proof: a RAM read that ends a clock early, a RAM left selected, instructions before data, no gap between frames, an answer nobody asked for, a read continued past the end of the flash, data lines driven too early after reset, a start-up frame cut short, a RAM write of the wrong length, the half-bytes of a read put together wrongly | `scripts/props.sh --mutants` |
| Review | a reader with the specification, this file and the RTL only, with memory models of their own: three findings about the flash, all fixed, and a second review of the fix | `docs/review/rtl-m7-findings.tsv` |
| Unit test | random fetches and data accesses at the bridge's own interfaces, with resets at random points, on ten boards, seven of them with a flash left in another mode before every start; lines driven from two sides are a failure; the unit test of the models themselves checks that each data-sheet rule they know is reported when it is broken | `tb/unit/bridge_tb.sv`, `tb/unit/models_tb.sv` |
| Simulation with memory models | firmware, compiled programs and random programs in lockstep with Spike, on boards with short and long round trip, without quad enable, with memories another project left in a different mode, after a reset inside a frame, at both ends of the clock range, and with the real power-up times | `docs/verification.md` section 5.6 |
| Netlist | the same firmware on the netlist of the final layout | `docs/tiny.md` |

The flash and RAM models in `tb/models` were written from the data sheets alone, without sight of the
bridge or of this file. That paid off: the RAM model rejected the first version of the bridge, which
raised the chip select inside the last byte of every RAM read (`docs/bugs.md`, entry 6). The first
memory model, written together with the bridge, had accepted it.
