// Start-up code and macros for the directed tests.
//
// mtvec is 0 after reset, so without further preparation a trap goes to address 0. The word
// there is the trap handler, and for TINY, whose RESET_PC is also 0, the reset entry as well;
// the memory word `armed` tells the two apart. This handler uses no CSR: it is what the tests
// of milestones M1 and M2 were written for. Tests that look at the trap CSRs or take interrupts
// add a handler of their own from trap.h.
//
// Register use (x0 to x15 only, so that the same source runs on RV32E):
//   x3  number of the current check, reported on failure
//   x4  scratch of the macros and the handler
//   x5  where the handler continues; points at `unexpected` unless a test expects a trap
//   x6  number of traps taken
//   x1, x2, x7 to x15 belong to the test
//
// The build defines DEPTH (FETCH_DEPTH of the configuration).

#ifndef TEST_H
#define TEST_H

// --- Markers read by the testbench (tb/tb_top.sv) ---------------------------------------------
// ROW n: the run counts only if hazard row n occurred. The runner knows which rows cannot occur
// in a configuration and memory mode (docs/spec.md section 8.2).
// T_BEGIN / T_END: between the commits of the two markers there are `n` instructions, whose
// extra cost is `c3` cycles with a three-entry fetch FIFO and `c1` with one entry (spec 5.14;
// with two entries no figure is specified).
#define ROW(n)        lui x0, 0x30000 + (n)
#define T_BEGIN       lui x0, 0x10000
#if DEPTH == 3
#define T_END(n, c3, c1)  lui x0, 0x20000 + (n) + 1 + (c3)
#elif DEPTH == 1
#define T_END(n, c3, c1)  lui x0, 0x20000 + 3 * ((n) + 1) + (c1)
#else
#define T_END(n, c3, c1)
#endif

// --- Checks -------------------------------------------------------------------------------------
#define TEST(n)          li x3, n
#define CHECK(reg, val)  li x4, val; bne reg, x4, fail
#define CHECK_REG(a, b)  bne a, b, fail
// The next trap continues at `label`. Every other trap is a failure.
#define TRAP_TO(label)   la x5, label

.macro TEST_BEGIN
  .section .vec0, "ax"
  .globl _vec0
_vec0:
  la   x4, armed
  lw   x4, 0(x4)
  bnez x4, handler
  la   x4, _start
  jr   x4
handler:
  mv   x4, x5
  la   x5, unexpected
  addi x6, x6, 1
  jr   x4

  .section .text.init, "ax"
  .globl _start
_start:
  // Every register is written before the first memory access (spec section 6).
  li x1, 0;  li x2, 0;  li x3, 0;  li x4, 0;  li x5, 0;  li x6, 0;  li x7, 0
  li x8, 0;  li x9, 0;  li x10, 0; li x11, 0; li x12, 0; li x13, 0; li x14, 0; li x15, 0
#ifndef __riscv_32e
  li x16, 0; li x17, 0; li x18, 0; li x19, 0; li x20, 0; li x21, 0; li x22, 0; li x23, 0
  li x24, 0; li x25, 0; li x26, 0; li x27, 0; li x28, 0; li x29, 0; li x30, 0; li x31, 0
#endif
  la   x5, unexpected
  la   x4, armed
  li   x7, 1
  sw   x7, 0(x4)
  li   x7, 0
  j    test_main
  .text
test_main:
.endm

.macro TEST_END
pass:
  li   x4, 1
  la   x7, tohost
  sw   x4, 0(x7)
1:j    1b
unexpected:
  li   x3, 1023
fail:
  slli x3, x3, 1
  ori  x3, x3, 1
  la   x7, tohost
  sw   x3, 0(x7)
1:j    1b

  .data
  .balign 4
armed:  .word 0
  .globl tohost
tohost: .word 0
  .balign 16
.endm

#endif
