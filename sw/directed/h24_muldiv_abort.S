// H24, second half, row 27: an access that faults drops the multiply or divide behind it in
// every phase of the operation, the last cycle included, and the next operation, of either kind,
// starts clean. The phase depends on how long the response takes, so the runner sweeps that.
// needs: M
// sweep: drsp 1 40
#include "test.h"

.macro ABORT first, second, result
  li   x11, 77
  TRAP_TO(1f)
  lw   x12, 0(x10)
  \first x11, x7, x8
  \first x13, x7, x8
  j    fail
1:\second x13, x7, x8
  CHECK(x11, 77)
  CHECK(x13, \result)
.endm

TEST_BEGIN
  lui  x10, 0x40000             // no memory there
  li   x7, 1000003
  li   x8, -7
  li   x3, 1
  ABORT mul,  mul,  -7000021
  ABORT mul,  div,  -142857
  ABORT mul,  rem,  4
  ABORT div,  mulh, -1
  ABORT div,  divu, 0
  ABORT divu, mul,  -7000021
  ABORT rem,  div,  -142857
  CHECK(x6, 7)
TEST_END
