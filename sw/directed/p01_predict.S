// The branch target buffer (docs/predictor.md): what each case costs. The costs are the only thing that a wrong buffer
// changes, so they are checked for every kind of prediction, right and wrong.
//
// Every section is a call of a small routine: the call loses 2 cycles because it is made once from each place, the
// return loses 2 because it is never predicted. All calls stand at 4 modulo 16, so that they use the same entry
// also with four entries, and no transfer in a routine stands there.
// needs: btb
#include "test.h"
#define MUL_WAITS (32 / MUL_STEP)

// Every entry becomes weak and belongs to a jump that is not made again, whatever it was.
.macro CLEAN
  .rept 32
  jal  x0, .+4
  .endr
.endm

// A call of a routine of n instructions with its return, which loses the given number of cycles between the two.
.macro CALL to, n, lost
  .balign 16
  T_BEGIN
  jal  x1, \to
  T_END(\n + 1, \lost + 4, 0)
.endm

.macro ALIAS k, n, lost
  .balign 16
  nop
  jal  x1, first_\k             // enters a jump that looks like the first instruction of second_\k
  CALL second_\k, \n, \lost
.endm

TEST_BEGIN
  la   x2, buf
  li   x9, 1

  TEST(1)                       // a loop of ten rounds: the first taken branch and the last one, which is not taken
  CLEAN
  li   x8, 0
  CALL loop, 32, 4
  CALL loop, 32, 2              // the entry has survived the end of the loop
  CALL loop, 32, 2
  CHECK(x8, 30)

  TEST(2)                       // two jumps with an instruction between them
  CLEAN
  CALL jumps, 4, 4
  CALL jumps, 4, 0
  CALL jumps, 4, 0

  TEST(3)                       // a jump to a jump: one cycle, because there is one register for a predicted address
  CLEAN
  CALL pair, 4, 4
  CALL pair, 4, 1
  CALL pair, 4, 1
  CLEAN
  CALL chain, 4, 6              // three in a row: still one, the third does not wait for the second
  CALL chain, 4, 1
  CALL chain, 4, 1
  CLEAN
  CALL behind_a_wait, 6, 3      // behind an instruction that is held in ID for a load: only that hold is left
  CALL behind_a_wait, 6, 1
  CALL behind_a_wait, 6, 1

  TEST(4)                       // a branch that changes its mind: weak and strong
  CLEAN
  li   x10, 0
  li   x9, 1
  CALL either, 4, 2             // taken, entered
  li   x9, 0
  CALL either, 5, 2             // not taken: a weak entry goes
  CALL either, 5, 0
  li   x9, 1
  CALL either, 4, 2             // entered again
  CALL either, 4, 0             // right: strong
  li   x9, 0
  CALL either, 5, 2             // not taken: only weak
  li   x9, 1
  CALL either, 4, 0
  li   x9, 0
  CALL either, 5, 2
  CALL either, 5, 2             // twice in a row: gone
  CALL either, 5, 0
  CHECK(x10, 6)

  TEST(5)                       // a target in another block of 16 KiB is never entered
  CLEAN
  CALL far, 2, 2
  CALL far, 2, 2
  CALL far, 2, 2

  TEST(6)                       // the block is that of the address behind the transfer
  CLEAN
  CALL over_the_border, 3, 2
  CALL over_the_border, 3, 0
  CALL back_from_border, 8, 4
  CALL back_from_border, 8, 4

  TEST(7)                       // an instruction that shares its entry and tag with a jump 16 KiB before it
  CLEAN
  li   x11, 5
  ALIAS alu, 2, 2
  CALL second_alu, 2, 0         // once is enough
  CHECK(x11, 7)
  li   x12, 0
  ALIAS load, 2, 2
  CALL second_load, 2, 0
  CHECK(x12, 0x1234)
  ALIAS store, 2, 2
  CALL second_store, 2, 0
  lw   x13, 4(x2)
  CHECK(x13, 0x1234)
  li   x9, 0
  ALIAS branch, 2, 2            // not taken
  CALL second_branch, 2, 0
  li   x9, 1
  ALIAS branch, 2, 2            // taken to another address: the entry is changed
  CALL second_branch, 2, 0
  CLEAN
  ALIAS jump, 2, 2              // the same with a JAL
  CALL second_jump, 2, 0
  CLEAN
  .rept 2                       // and with an entry that is strong: it takes two tries
  .balign 16
  nop
  jal  x1, first_jump
  .endr
  CALL second_jump, 2, 2
  CALL second_jump, 2, 2
  CALL second_jump, 2, 0

  TEST(8)                       // where the instruction costs as much anyway, the wrong prediction is free
  CLEAN
  ALIAS return, 1, 0
  la   x7, second_through + 8
  CLEAN
  CALL second_through, 2, 2     // also a JALR that goes to the very address that was predicted is redirected
  ALIAS through, 2, 2
  CLEAN
  li   x14, 0
  csrw mscratch, x11
  CALL second_csr, 2, 3
  ALIAS csr, 2, 3
  CHECK(x14, 7)
  CALL second_fence, 2, 4       // the flush in WB decides, as always
  ALIAS fence, 2, 4
  la   x7, second_mret + 4
  csrw mepc, x7
  CALL second_mret, 2, 4
  ALIAS mret, 2, 4
#ifdef EXT_M
  li   x9, 7
  li   x15, 6
  CALL second_multiply, 2, MUL_WAITS
  ALIAS multiply, 2, MUL_WAITS
  CHECK(x15, 7 * 7 * 6)
  CALL second_divide, 2, 34
  ALIAS divide, 2, 34
  CHECK(x15, 6)
#endif

  TEST(9)                       // a strong jump is overwritten; FENCE.I does not clear the buffer
  CLEAN
  li   x11, 0
  .rept 3
  .balign 16
  nop
  jal  x1, changed
  .endr
  CHECK(x11, 0)
  la   x7, new
  lw   x7, 0(x7)
  la   x8, changed
  sw   x7, 0(x8)
  fence.i
  CALL changed, 3, 2
  CHECK(x11, 3)
TEST_END
buf:  .word 0x1234, 0, 0, 0
new:  addi x11, x11, 1

  .section .text.routines, "ax"
  .balign 16
loop:
  li   x7, 10
1:addi x7, x7, -1
  addi x8, x8, 1
  bnez x7, 1b
  ret

  .balign 16
jumps:
  j    1f
  ebreak
1:addi x8, x8, 1
  j    2f
  ebreak
2:ret

  .balign 16
pair:
  j    1f
  ebreak
1:j    2f
  ebreak
2:addi x8, x8, 1
  ret

  .balign 16
chain:
  j    1f
  ebreak
1:j    2f
  .space 16
2:j    3f
  .space 8
3:ret

  .balign 16
behind_a_wait:
  lw   x13, 0(x2)
  addi x13, x13, 1
  j    1f
  ebreak
1:nop
  nop
  ret

  .balign 16
either:
  addi x8, x8, 1
  nop
  bnez x9, 1f
  addi x10, x10, 1
1:ret

  .balign 16
changed:
  j    1f                       // becomes addi x11, x11, 1
  addi x11, x11, 2
1:ret

  .balign 16
far:
  j    far_target

  .balign 16384
  .space 16384 - 8
over_the_border:                // the jump is the last word of its block
  addi x8, x8, 1
  j    1f
  ebreak
1:ret
  .space 16384 - 8 - 12
back_from_border:               // and here the branch goes back into the block that ends with it
  li   x7, 3
1:addi x7, x7, -1
  bnez x7, 1b
  ret
far_target:
  ret

// first_K jumps; second_K is 16 KiB behind it and begins with the instruction to be tried.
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
  ret
  ebreak
  ebreak
.endm
  .balign 16384
  FIRST alu
  FIRST load
  FIRST store
  FIRST branch
  FIRST return
  FIRST csr
  FIRST fence
  FIRST mret
  FIRST jump
  FIRST through
#ifdef EXT_M
  FIRST divide
  FIRST multiply
#endif
  .balign 16384
  SECOND alu,    addi x11, x11, 1
  SECOND load,   lw   x12, 0(x2)
  SECOND store,  sw   x12, 4(x2)
  SECOND branch, bnez x9, .+4
  SECOND return, ret
  SECOND csr,    csrr x14, mscratch
  SECOND fence,  fence.i
  SECOND mret,   mret
  SECOND jump,   jal  x0, .+4
  .balign 64
second_through:
  jr   x7
  ebreak
  ret
#ifdef EXT_M
  SECOND divide, div  x15, x15, x9
  SECOND multiply, mul x15, x15, x9
#endif
