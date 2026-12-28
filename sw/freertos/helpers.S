// Two functions of the kernel test that C cannot express.
//
// Register check for a task: puts a value of its own into every register, checks all of them, and starts over
// with other values. Another task that gets the processor in between must not leave a trace.
//
//   int reg_check_spin(uint32_t seed, volatile uint32_t *rounds)     only interrupted: by the tick and by the software interrupt
//   int reg_check_yield(uint32_t seed, volatile uint32_t *rounds)    also gives the processor away itself
//
// Both return only after a difference. Not covered: x3 and x4, which the port does not save because no code
// here changes them, and x2, without which nothing below would work.

  .macro REG_CHECK name, yield
  .globl \name
\name:
  addi sp, sp, -16
  sw   ra, 12(sp)
  sw   a1, 8(sp)
  sw   a0, 4(sp)
1:lw   x5, 4(sp)                // x5: the value of this round, every other register: x5 + 64 * number
  li   x6, 0x01000193
  add  x5, x5, x6
  sw   x5, 4(sp)
  addi x1, x5, 64
  .irp n, 6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  addi x\n, x5, 64 * \n
  .endr
  .if \yield
  ecall
  .else
  .rept 32
  nop
  .endr
  .endif
  addi x1, x1, -64
  bne  x1, x5, 2f
  .irp n, 6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  addi x\n, x\n, -64 * \n
  bne  x\n, x5, 2f
  .endr
  lw   x6, 4(sp)
  bne  x5, x6, 2f
  lw   x6, 8(sp)
  lw   x7, 0(x6)
  addi x7, x7, 1
  sw   x7, 0(x6)
  j    1b
2:li   a0, 1
  lw   ra, 12(sp)
  addi sp, sp, 16
  ret
  .endm

  .text
  REG_CHECK reg_check_spin, 0
  REG_CHECK reg_check_yield, 1

// void store_at(uint32_t time, volatile uint32_t *address, uint32_t value)
//
// A store a fixed number of cycles behind the moment when the low word of mtime is `time`, exact to the cycle with
// one-cycle memories. The last stretch of the wait is a jump into a row of NOPs, one for each cycle that is left.
// If the time is over already, the store comes at once.
  .globl store_at
store_at:
  li   t0, 0x0200BFF8
  li   t3, 100
1:lw   t1, 0(t0)
  sub  t1, a0, t1
  bltz t1, 2f
  bgeu t1, t3, 1b
  la   t2, 2f
  slli t1, t1, 2
  sub  t2, t2, t1
  jr   t2
  .rept 100
  nop
  .endr
2:sw   a2, 0(a1)
  ret
