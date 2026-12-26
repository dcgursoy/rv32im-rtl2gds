// H15: synchronous exceptions, every cause of milestone M1 (no SYSTEM opcode yet): commit flush
// to the trap vector, 4 cycles. The trapping instruction changes nothing.
#include "test.h"
#define BAD 0x40000000

.macro ILLEGAL word
  li   x8, 0x99
  TRAP_TO(1f)
  .word \word
  j    fail
1:CHECK(x8, 0x99)
  addi x14, x14, 1
.endm

// A transfer whose target has bit 1 set: the transfer itself traps and writes no link.
.macro BADJUMP insn:vararg
  li   x8, 0x99
  TRAP_TO(1f)
  \insn
  j    fail
1:CHECK(x8, 0x99)
  addi x14, x14, 1
.endm

.macro FAULT insn:vararg
  li   x8, 0x99
  TRAP_TO(1f)
  \insn
  j    fail
1:CHECK(x8, 0x99)
  addi x14, x14, 1
.endm

TEST_BEGIN
  ROW(15)
  la   x9, buf
  li   x2, BAD
  li   x1, 0x12345678
  sw   x1, 0(x9)
  li   x14, 0

  // Cost of an exception entry. The handler path is ten instructions, the trapping one
  // included; they lose 4 cycles for the trap, 1 for a load-use pair and 2 for each of the two
  // taken transfers. With a one-entry FIFO only the trap costs anything, 2 cycles.
  TEST(1)
  TRAP_TO(1f)
  nop
  nop
  nop
  T_BEGIN
  .word 0
  nop
1:T_END(10, 9, 2)
  addi x14, x14, 1

  TEST(2)                       // illegal instructions; x8 is their rd where they have one
  ILLEGAL 0x00000000
  ILLEGAL 0xFFFFFFFF
  ILLEGAL 0x0000040B            // custom-0
  ILLEGAL 0x42001413            // SLLI with a bad funct7
  ILLEGAL 0x02105413            // SRLI with shamt bit 5
  ILLEGAL 0x40101433            // SLL with funct7 0x20
  ILLEGAL 0x80000433            // OP with funct7 0x40
  ILLEGAL 0x0000B403            // LD (load, funct3 3)
  ILLEGAL 0x0000E403            // load, funct3 6
  ILLEGAL 0x0000F403            // load, funct3 7
  ILLEGAL 0x0000B023            // store, funct3 3
  ILLEGAL 0x00002063            // branch, funct3 2
  ILLEGAL 0x00001467            // JALR with funct3 1
  ILLEGAL 0x0000200F            // MISC-MEM, funct3 2
  ILLEGAL 0x0000A42F            // AMO opcode
  ILLEGAL 0x00000401            // a compressed instruction
#ifndef EXT_M
  ILLEGAL 0x02000433            // MUL without the M extension
#endif
#ifdef __riscv_32e
  ILLEGAL 0x00000813            // ADDI x16 on RV32E
  ILLEGAL 0x00080413            // ADDI x8, x16
  ILLEGAL 0x01000433            // ADD x8, x0, x16
#endif

  TEST(3)                       // instruction address misaligned
  BADJUMP jal x8, 2f + 2
  BADJUMP beq x0, x0, 2f + 2
  BADJUMP bne x2, x0, 2f + 2
  BADJUMP blt x0, x2, 2f + 2
  BADJUMP bge x2, x0, 2f + 2
  BADJUMP bltu x0, x2, 2f + 2
  BADJUMP bgeu x2, x0, 2f + 2
  la   x7, 2f
  BADJUMP jalr x8, 2(x7)
  BADJUMP jalr x8, 3(x7)
  j    2f
  .balign 4
2:bne  x0, x0, 2b + 2           // not taken: no trap

  TEST(4)                       // misaligned data addresses, every size; no request is made
  FAULT lw  x8, 1(x9)
  FAULT lw  x8, 2(x9)
  FAULT lw  x8, 3(x9)
  FAULT lh  x8, 1(x9)
  FAULT lh  x8, 3(x9)
  FAULT lhu x8, 1(x9)
  FAULT sw  x0, 1(x9)
  FAULT sw  x0, 2(x9)
  FAULT sw  x0, 3(x9)
  FAULT sh  x0, 1(x9)
  FAULT sh  x0, 3(x9)
  FAULT lw  x8, 1(x2)           // misaligned and unmapped: misaligned wins, no request
  lw   x7, 0(x9)
  CHECK_REG(x7, x1)

  TEST(5)                       // access faults
  FAULT lw  x8, 0(x2)
  FAULT lh  x8, 2(x2)
  FAULT lhu x8, 0(x2)
  FAULT lb  x8, 3(x2)
  FAULT lbu x8, 1(x2)
  FAULT sw  x1, 0(x2)
  FAULT sh  x1, 2(x2)
  FAULT sb  x1, 3(x2)

  TEST(6)                       // instruction access fault: the jump retires, its target traps
  li   x8, 0
  TRAP_TO(1f)
  jalr x8, 0(x2)
0:j    fail
1:la   x7, 0b
  CHECK_REG(x8, x7)
  addi x14, x14, 1

  TEST(7)                       // the consumer of a load that faults: never executed
  li   x8, 0x99
  li   x7, 0x42
  TRAP_TO(1f)
  lw   x7, 0(x2)
  addi x8, x7, 0
  j    fail
1:CHECK(x8, 0x99)
  CHECK(x7, 0x42)
  addi x14, x14, 1

  TEST(8)                       // two faults in a row: only the older one is taken
  TRAP_TO(1f)
  .word 0
  .word 0
  j    fail
1:addi x14, x14, 1
  TRAP_TO(1f)
  lw   x7, 0(x2)
  .word 0
  j    fail
1:addi x14, x14, 1
  TRAP_TO(1f)
  lw   x7, 0(x2)
  lw   x7, 1(x9)
  j    fail
1:addi x14, x14, 1

  TEST(9)                       // a wrong-path fault is not taken
  beqz x0, 1f
  .word 0
1:beqz x0, 1f
  lw   x7, 0(x2)
1:beqz x0, 1f
  nop
  .word 0
1:
  TEST(10)                      // one trap for each of the cases above, no more
  CHECK_REG(x6, x14)
TEST_END
buf: .word 0, 0, 0, 0
