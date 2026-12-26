// Every CSR of docs/spec.md section 3.2: reset value, writable bits, bits that ignore writes;
// addresses that do not exist and writes to read-only ones trap.
#include "test.h"
#include "trap.h"

// The bits of `mask` can be written, the others read `fixed`.
.macro FIELDS csr, mask, fixed
  li   x7, -1
  csrw \csr, x7
  csrr x8, \csr
  CHECK(x8, (\mask) | (\fixed))
  csrw \csr, x0
  csrr x8, \csr
  CHECK(x8, \fixed)
  li   x7, 0x5A5AA5A5
  csrrs x8, \csr, x7
  CHECK(x8, \fixed)
  csrrc x8, \csr, x7
  CHECK(x8, ((\mask) & 0x5A5AA5A5) | (\fixed))
  csrr x8, \csr
  CHECK(x8, \fixed)
.endm

.macro READS csr, val
  csrr x8, \csr
  CHECK(x8, \val)
.endm

// csrr x8 and csrw x0 of an address that does not exist
.macro ABSENT addr
  li   x8, 0x99
  li   x11, 0x00002473 | (\addr << 20)
  TRAPS 2, 0, .word 0x00002473 | (\addr << 20)
  CHECK(x8, 0x99)
.endm

TEST_BEGIN
  TEST(1)                       // reset values
  READS mstatus, 0x1800
  READS mstatush, 0
  READS mie, 0
  READS mtvec, 0
  READS mcountinhibit, 0
  READS mscratch, 0
  READS mepc, 0
  READS mcause, 0
  READS mtval, 0
  READS mip, 0
#ifdef __riscv_mul
  .equ MISA_M, 0x1000
#else
  .equ MISA_M, 0
#endif
#ifdef __riscv_32e
  READS misa, 0x40000010 + MISA_M
#else
  READS misa, 0x40000100 + MISA_M
#endif
  READS mvendorid, 0
  READS mhartid, 0
  READS mconfigptr, 0
  TRAP_SETUP

  TEST(2)                       // no request is pending, so mstatus.MIE and mie are free to move
  FIELDS mstatus, 0x88, 0x1800
  FIELDS mie, 0x888, 0
  FIELDS mscratch, 0xFFFFFFFF, 0
  FIELDS mtval, 0xFFFFFFFF, 0
  FIELDS mepc, 0xFFFFFFFC, 0
  FIELDS mstatush, 0, 0
  FIELDS mip, 0, 0

  TEST(3)                       // performance monitors: legal, read 0, ignore writes
  FIELDS mhpmcounter3, 0, 0
  FIELDS mhpmcounter17, 0, 0
  FIELDS mhpmcounter31, 0, 0
  FIELDS mhpmcounter3h, 0, 0
  FIELDS mhpmcounter31h, 0, 0
  FIELDS mhpmevent3, 0, 0
  FIELDS mhpmevent31, 0, 0

  TEST(4)                       // mcause holds every supported code
  .irp code, 0, 1, 2, 3, 4, 5, 6, 7, 11, 0x80000003, 0x80000007, 0x8000000B
  li   x7, \code
  csrw mcause, x7
  csrr x8, mcause
  CHECK_REG(x8, x7)
  .endr

  TEST(5)                       // mtvec: a trap goes where it points
  la   x7, 1f
  csrw mtvec, x7
  csrr x8, mtvec
  CHECK_REG(x8, x7)
  .word 0
  j    fail
  .balign 4
1:TRAP_SETUP

  TEST(6)                       // addresses that do not exist
  .irp a, 0x000, 0x001, 0x100, 0x180, 0x302, 0x303, 0x306, 0x30A, 0x311, 0x312, 0x321, 0x322
  ABSENT \a
  .endr
  .irp a, 0x345, 0x34A, 0x3A0, 0x3B0, 0x747, 0x7B0, 0x7C0, 0xB01, 0xB20, 0xB81, 0xBA0, 0xBC0
  ABSENT \a
  .endr
  .irp a, 0xC00, 0xC01, 0xC02, 0xC80, 0xC82, 0xF10, 0xF16, 0xFFF
  ABSENT \a
  .endr

  TEST(7)                       // writes to read-only addresses, and the reads that are legal
  ILLEGAL_WORD 0xF1101073       // csrw mvendorid, x0
  ILLEGAL_WORD 0xF140E473       // csrrsi x8, mhartid, 1
  ILLEGAL_WORD 0xF1407073 | (3 << 15)
  ILLEGAL_WORD 0xF1405473       // csrrwi x8, mhartid, 0: writes, although it is 0
  li   x8, 0x99
  csrrs x8, mhartid, x0
  CHECK(x8, 0)
  li   x8, 0x99
  csrrc x8, mhartid, x0
  CHECK(x8, 0)
  csrrsi x8, mvendorid, 0
  csrrci x8, mvendorid, 0

  TEST(8)                       // SYSTEM words next to the legal ones
  ILLEGAL_WORD 0x00004073       // funct3 100
  ILLEGAL_WORD 0x34004473       // the same on mscratch
  ILLEGAL_WORD 0x00200073       // URET
  ILLEGAL_WORD 0x10200073       // SRET
  ILLEGAL_WORD 0x7B200073       // DRET
  ILLEGAL_WORD 0x12000073       // SFENCE.VMA
  ILLEGAL_WORD 0x000000F3       // ECALL with rd 1
  ILLEGAL_WORD 0x00008073       // ECALL with rs1 1
  ILLEGAL_WORD 0x00108073       // EBREAK with rs1 1
  ILLEGAL_WORD 0x302000F3       // MRET with rd 1
  ILLEGAL_WORD 0x30208073       // MRET with rs1 1
  ILLEGAL_WORD 0x105000F3       // WFI with rd 1
TEST_END
TRAP_CODE
