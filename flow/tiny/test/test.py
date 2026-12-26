# SPDX-License-Identifier: Apache-2.0
"""Runs the self-test firmware (selftest.hex, source sw/tiny/selftest.S) on the chip's pins.

The firmware checks every kind of memory access, the error responses, the timer interrupt, the
external interrupt, calls with a stack in the RAM and a sort, and reports on uo_out. This side
plays the board: clock, reset, inputs and the interrupt. The memory models count every violation
of their data sheets, and any violation fails the test.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, Timer

PERIOD_NS = 40                  # 25 MHz
INPUTS = 0x15                   # the firmware copies these six inputs to the outputs once
WANT_IRQ, TOOK_IRQ, PASSED = 0x2A, 0x40, 0xA5


async def firmware(dut, *, late=False, quad=True, delay_ns=5.0, limit=400_000):
    """One run from reset. Returns the number of clock cycles until the firmware reports."""
    cocotb.start_soon(Clock(dut.clk, PERIOD_NS, unit="ns").start())
    dut.delay.value = delay_ns
    dut.quad.value = int(quad)
    dut.ena.value = 1
    option = 0x80 if late else 0
    dut.ui_in.value = option | INPUTS
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    await Timer(7, unit="ns")
    assert int(dut.uio_oe.value) == 0, "the bidirectional pins are not released in reset"
    dut.rst_n.value = 1
    seen, cycles = [], 0
    while cycles < limit:
        await RisingEdge(dut.clk)
        cycles += 1
        if not dut.uo_out.value.is_resolvable:
            assert cycles < 5, f"uo_out is {dut.uo_out.value} in cycle {cycles}"
            continue
        out = int(dut.uo_out.value)
        if seen and seen[-1] == out:
            continue
        seen.append(out)
        if out == WANT_IRQ:
            await Timer(3, unit="ns")
            dut.ui_in.value = option | INPUTS | 0x40
        elif out == TOOK_IRQ:
            await Timer(3, unit="ns")
            dut.ui_in.value = option | INPUTS
        elif out == PASSED or out & 0xC0 == 0xC0:
            break
    dut._log.info("%d cycles, outputs %s", cycles, " ".join(f"{v:02x}" for v in seen))
    assert seen == [0x00, INPUTS, WANT_IRQ, TOOK_IRQ, PASSED], "wrong sequence of outputs"
    assert int(dut.violations.value) == 0, "the memory models report violations"
    return cycles


@cocotb.test()
async def quad_read(dut):
    """Flash with quad reads, sampling one period after the clock edge."""
    await firmware(dut)


@cocotb.test()
async def late_sampling(dut):
    """The read-sample option, with a round trip the early sampling could not serve."""
    await firmware(dut, late=True, delay_ns=22.0)


@cocotb.test()
async def single_bit_read(dut):
    """A flash as it leaves the factory, without quad reads."""
    await firmware(dut, quad=False)
