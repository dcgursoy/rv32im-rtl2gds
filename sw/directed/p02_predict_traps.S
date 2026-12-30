// The branch target buffer (docs/predictor.md) next to traps: an instruction that was taken for a jump, and that traps or
// returns from a trap. What IF fetched behind it must leave no trace, and the trap must name the right addresses.
//
// second_K shares its entry and tag with the jump at first_K, 16 KiB before it, so IF goes on at second_K + 8, where
// an EBREAK stands. Each case runs without the wrong prediction and then with it. Which predictions really happen is
// counted by the coverage bins predict/ and follow/ (docs/coverage.md).
// needs: btb
#include "test.h"
#include "trap.h"

.macro CLEAN
  .rept 32
  jal  x0, .+4
  .endr
.endm

// Two runs of `call`, which ends at the trap handler and continues at x5; the second with the wrong prediction.
.macro BOTH k, cause
  .irp guess, 0, 1
  CLEAN
  .if \guess
  jal  x1, first_\k
  .endif
  la   x5, 1f
  jal  x1, second_\k
  j    fail
1:CHECK(x12, \cause)
  la   x4, second_\k
  bne  x13, x4, fail
  bne  x14, x11, fail
  .endr
.endm

TEST_BEGIN
  TRAP_SETUP
  li   x8, 0x99
  li   x9, 0x40000000            // no memory there

  TEST(1)                       // traps that are known in ID
  li   x11, 0
  BOTH ecall, 11
  BOTH illegal, 2

  TEST(2)                       // traps that are found in EX
  la   x11, second_branch + 6
  BOTH branch, 0
  la   x11, second_jump + 6
  BOTH jump, 0
  li   x11, 0x40000001
  BOTH load, 4

  TEST(3)                       // and in MEM, a cycle or more after the wrong prediction was undone
  li   x11, 0x40000000
  BOTH fault, 5
  BOTH store, 7
  CHECK(x8, 0x99)

  TEST(4)                       // MRET
  .irp guess, 0, 1
  CLEAN
  .if \guess
  jal  x1, first_mret
  .endif
  la   x7, 1f
  csrw mepc, x7
  jal  x1, second_mret
  j    fail
1:nop
  .endr

  TEST(5)                       // a jump in the last word of memory to an address behind it, not predicted and then predicted
  CLEAN
  li   x7, 0x803FFFFC
  la   x8, over_the_end
  lw   x8, 0(x8)
  sw   x8, 0(x7)
  fence.i
  li   x11, 0x80400004
  .rept 3
  la   x5, 1f
  jalr x1, 0(x7)
  j    fail
1:CHECK(x12, 1)
  bne  x13, x11, fail
  bne  x14, x11, fail
  .endr
  CHECK(x6, 17)
TEST_END
over_the_end:
  jal  x0, .+8                  // not run here

  TRAP_CODE

  .section .text.routines, "ax"
.macro FIRST k
  .balign 64
first_\k:
  j    1f
  ebreak
1:ret
.endm
.macro SECOND k, insn:vararg
  .balign 64
second_\k:
  \insn
  ebreak
  ebreak
.endm
  .balign 16384
  FIRST ecall
  FIRST illegal
  FIRST branch
  FIRST jump
  FIRST load
  FIRST fault
  FIRST store
  FIRST mret
  .balign 16384
  SECOND ecall,   ecall
  SECOND illegal, .word 0
  SECOND branch,  beq  x0, x0, .+6
  SECOND jump,    jal  x8, .+6
  SECOND load,    lw   x8, 1(x9)
  SECOND fault,   lw   x8, 0(x9)
  SECOND store,   sw   x8, 0(x9)
  SECOND mret,    mret
