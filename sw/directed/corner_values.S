// Every register operation with every pair of 0, 1, -1, the largest, the smallest and an ordinary
// value; every operation with an immediate on the same values; every branch, taken or not. The
// results are folded into a checksum, which scripts/corner_values.py computes from the
// definitions of the operations.
#include "test.h"
#define N 6
#define SUM_I 0x5C89BD64
#define SUM_M 0x235E0F1F

.macro FOLD reg               // x14 = rotate left(x14, 1) + reg
  srli x7, x14, 31
  slli x14, x14, 1
  or   x14, x14, x7
  add  x14, x14, \reg
.endm

.macro OPS list:vararg
  .irp op, \list
  \op  x8, x1, x2
  FOLD x8
  .endr
.endm

.macro BRANCHES list:vararg
  .irp op, \list
  li   x8, 1
  \op  x1, x2, 1f
  li   x8, 0
1:FOLD x8
  .endr
.endm

.macro IMMS imm:vararg
  .irp i, \imm
  .irp op, addi, slti, sltiu, xori, ori, andi
  \op  x8, x1, \i
  FOLD x8
  .endr
  .endr
.endm

.macro SHIFTS amount:vararg
  .irp i, \amount
  .irp op, slli, srli, srai
  \op  x8, x1, \i
  FOLD x8
  .endr
  .endr
.endm

TEST_BEGIN
  li   x3, 1
  li   x14, 0
  la   x9, values
  li   x10, 0
outer:
  slli x7, x10, 2
  add  x7, x7, x9
  lw   x1, 0(x7)
  IMMS 0, 1, -1, 2047, -2048
  SHIFTS 0, 1, 31
  li   x11, 0
inner:
  slli x7, x11, 2
  add  x7, x7, x9
  lw   x2, 0(x7)
  OPS  add, sub, sll, slt, sltu, xor, srl, sra, or, and
#ifdef EXT_M
  OPS  mul, mulh, mulhsu, mulhu, div, divu, rem, remu
#endif
  BRANCHES beq, bne, blt, bge, bltu, bgeu
  addi x11, x11, 1
  li   x4, N
  bne  x11, x4, inner
  addi x10, x10, 1
  li   x4, N
  bne  x10, x4, outer
#ifdef EXT_M
  CHECK(x14, SUM_M)
#else
  CHECK(x14, SUM_I)
#endif
TEST_END
values: .word 0, 1, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 0x5A3C96E1
