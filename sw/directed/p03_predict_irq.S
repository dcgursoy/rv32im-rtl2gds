// The branch target buffer (docs/predictor.md) next to interrupts: an external interrupt that becomes visible in each cycle around
// a wrong prediction and around a right one. It returns to the instruction that comes next in the program, never to
// the predicted address, and nothing is executed twice. In zero-wait runs the latency of every interrupt is
// compared with the table of spec section 3.4, in which a CSR instruction keeps its row when it is also redirected.
// needs: btb
#include "test.h"
#include "trap.h"
#define SWEEP 24

// `to` is called with an interrupt `d` cycles after the store that requests it, d = 1 to SWEEP. first_K is called twice before:
// that enters its jump, whatever the entry held. The calls stand at 4 modulo 16, the jumps at 0 (see p01_predict.S).
.macro MEET k, to, right=0
  li   x10, 1
  j    2f
  .balign 64
1:nop
2:sw   x0, IRQ_COUNT(x0)
  slli x9, x10, 16
  li   x4, SRC_EXT
  or   x9, x9, x4
  li   x13, TB_IRQ
  .balign 16
  nop
  jal  x1, first_\k
  .balign 16
  nop
  jal  x1, first_\k
  sw   x9, TB_AT0(x13)
  .balign 16
  nop
  jal  x1, \to
3:lw   x7, IRQ_COUNT(x0)
  beqz x7, 3b
  li   x4, 1
  bne  x7, x4, fail
  .if \right == 0
  lw   x7, IRQ_EPC(x0)          // never the predicted address, where an EBREAK stands
  la   x4, \to + 8
  beq  x7, x4, fail
  .endif
  addi x10, x10, 1
  li   x4, SWEEP + 1
  bne  x10, x4, 1b
.endm

TEST_BEGIN
  TRAP_SETUP
  la   x2, buf
  li   x7, SRC_EXT
  csrw mie, x7
  csrsi mstatus, 8

  TEST(1)                       // wrong predictions
  li   x11, 0
  MEET alu, second_alu
  CHECK(x11, SWEEP)
  li   x12, 0
  MEET load, second_load
  CHECK(x12, 0x1234)
  MEET store, second_store
  lw   x12, 4(x2)
  CHECK(x12, 0x1234)
  li   x12, 0x4321
  csrw mscratch, x12
  li   x14, 0
  MEET csr, second_csr
  CHECK(x14, 0x4321)
  MEET fence, second_fence
#ifdef EXT_M
  li   x15, 1
  li   x8, 3
  MEET multiply, second_multiply
  li   x4, 0xC21CB8E1           // 3 to the power of SWEEP, 32 bits
  bne  x15, x4, fail
#endif

  TEST(2)                       // a right one
  MEET right, first_right, 1
TEST_END
buf: .word 0x1234, 0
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
  ret
  ebreak
  ebreak
.endm
  .balign 16384
  FIRST alu
  FIRST load
  FIRST store
  FIRST csr
  FIRST fence
#ifdef EXT_M
  FIRST multiply
#endif
  FIRST right
  .balign 16384
  SECOND alu,    addi x11, x11, 1
  SECOND load,   lw   x12, 0(x2)
  SECOND store,  sw   x12, 4(x2)
  SECOND csr,    csrr x14, mscratch
  SECOND fence,  fence.i
#ifdef EXT_M
  SECOND multiply, mul x15, x15, x8
#endif
