// RV32E: CSR instructions with a register field above 15 are illegal and change no CSR. Spike
// writes the CSR and then traps (docs/spec.md section 8.1), so this runs without it.
// needs: E
// lockstep: off
#include "test.h"
#include "trap.h"

TEST_BEGIN
  TRAP_SETUP
  li   x7, 0x1234
  csrw mscratch, x7
  TEST(1)
  ILLEGAL_WORD 0x34039873       // csrrw x16, mscratch, x7
  ILLEGAL_WORD 0x3403AFF3       // csrrs x31, mscratch, x7
  ILLEGAL_WORD 0x3403B873       // csrrc x16, mscratch, x7
  ILLEGAL_WORD 0x34025873       // csrrwi x16, mscratch, 4
  ILLEGAL_WORD 0x34081473       // csrrw x8, mscratch, x16
  ILLEGAL_WORD 0x340FA073       // csrrs x0, mscratch, x31
  csrr x8, mscratch
  CHECK_REG(x8, x7)

  TEST(2)                       // the immediate of the I forms is not a register: 16 to 31 are fine
  csrrwi x8, mscratch, 31
  CHECK_REG(x8, x7)
  csrrci x8, mscratch, 16
  CHECK(x8, 31)
  csrr x8, mscratch
  CHECK(x8, 15)
TEST_END
TRAP_CODE
