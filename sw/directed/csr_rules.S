// CSR behaviour in which the core and Spike make different legal choices (docs/spec.md section
// 8.1, reconciliation table). These tests check themselves.
// lockstep: off
#include "test.h"
#include "trap.h"

.macro ABSENT addr
  li   x8, 0x99
  li   x11, 0x00002473 | (\addr << 20)
  TRAPS 2, 0, .word 0x00002473 | (\addr << 20)
  CHECK(x8, 0x99)
.endm

TEST_BEGIN
  TRAP_SETUP

  TEST(1)                       // misa ignores writes
  csrr x7, misa
  csrw misa, x0
  csrr x8, misa
  CHECK_REG(x8, x7)
  li   x1, -1
  csrrs x8, misa, x1
  csrr x8, misa
  CHECK_REG(x8, x7)
  csrrc x8, misa, x1
  csrr x8, misa
  CHECK_REG(x8, x7)

  TEST(2)                       // mtvec: direct mode only
  li   x1, -1
  csrw mtvec, x1
  csrr x8, mtvec
  CHECK(x8, 0xFFFFFFFC)
  la   x7, trap_vec
  ori  x1, x7, 1
  csrw mtvec, x1
  csrr x8, mtvec
  CHECK_REG(x8, x7)

  TEST(3)                       // mcause keeps bit 31 and the low five bits
  li   x1, -1
  csrw mcause, x1
  csrr x8, mcause
  CHECK(x8, 0x8000001F)
  li   x1, 0x7FFFFFE0
  csrw mcause, x1
  csrr x8, mcause
  CHECK(x8, 0)

  TEST(4)                       // identification
  csrr x8, marchid
  CHECK(x8, 0)
  csrr x8, mimpid
  CHECK(x8, 1)

  TEST(5)                       // trigger and debug registers are absent
  .irp a, 0x7A0, 0x7A1, 0x7A2, 0x7A3, 0x7A4, 0x7A5, 0x7A8, 0x7AA
  ABSENT \a
  .endr

  TEST(6)                       // mcountinhibit: two writable bits
  li   x1, -1
  csrw mcountinhibit, x1
  csrr x8, mcountinhibit
  CHECK(x8, 5)
  csrw mcountinhibit, x0
  csrr x8, mcountinhibit
  CHECK(x8, 0)

  TEST(7)                       // IR: the instruction that sets it is counted, the one that clears it is not
  csrw minstret, x0
  csrwi mcountinhibit, 4
  csrr x7, minstret
  nop
  nop
  csrr x8, minstret
  CHECK(x7, 1)
  CHECK(x8, 1)
  csrwi mcountinhibit, 0
  csrr x8, minstret
  csrr x10, minstret
  CHECK(x8, 1)
  CHECK(x10, 2)

  TEST(8)                       // CY stops mcycle and nothing else
  csrwi mcountinhibit, 1
  csrr x7, mcycle
  csrr x1, minstret
  nop
  nop
  csrr x8, mcycle
  csrr x2, minstret
  CHECK_REG(x8, x7)
  sub  x2, x2, x1
  CHECK(x2, 4)
  csrwi mcountinhibit, 0

  TEST(9)                       // a stopped counter can still be written
  csrwi mcountinhibit, 5
  li   x1, 0x1234
  csrw mcycle, x1
  csrw minstret, x1
  csrw mcycleh, x1
  csrw minstreth, x1
  csrr x7, mcycle
  csrr x8, minstret
  CHECK_REG(x7, x1)
  CHECK_REG(x8, x1)
  csrr x7, mcycleh
  csrr x8, minstreth
  CHECK_REG(x7, x1)
  CHECK_REG(x8, x1)
  csrwi mcountinhibit, 0
TEST_END
TRAP_CODE
