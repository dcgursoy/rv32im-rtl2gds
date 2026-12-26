// Self-test of the TINY system (docs/spec.md section 10.2), run from the flash: every kind of
// access the bridge and the address decode serve, the error responses, both interrupts that come
// from outside the core, calls with a stack in the RAM, and a sort. RV32E, sw/common/tiny_sys.ld
// with COPY_DATA=1.
//
// It reports through the GPIO outputs, so that it runs on a board as well as in tb/tb_tiny_sys.sv,
// in the Tiny Tapeout project's test and on the netlist:
//   0x2A          an external interrupt is wanted: raise ui_in[6] and hold it
//   0x40          it was taken: lower ui_in[6]
//   0xA5          all checks passed
//   0xC0 + n      check n failed
// In between the outputs show bits 5:0 of the inputs once (check 4).
//
// Registers: gp number of the check, tp and a4 scratch of the handler and of CHECK, s0 interrupts
// taken, s1 where the next exception continues (0: none is expected), a5 its cause.

#define RAM    0x01000000
#define TIMER  0x02000000
#define GPIO   0x03000000

#define TEST(n)          li gp, n
#define CHECK(reg, val)  li tp, val; bne reg, tp, fail
#define EXPECT_TRAP(l)   la s1, l

  .section .vec0, "ax"
  .globl _vec0
_vec0:
  j    _start

  .section .text.init, "ax"
  .globl _start
_start:
  .irp r, x1,x2,x3,x4,x5,x6,x7,x8,x9,x10,x11,x12,x13,x14,x15
  li   \r, 0
  .endr
  la   t0, handler
  csrw mtvec, t0
  // --- 1: copy the initialised data to the RAM, then compare it -----------------------------------
  TEST(1)
  la   t0, _data_load
  la   t1, _data
  la   t2, _data_end
1:lw   a0, 0(t0)
  sw   a0, 0(t1)
  addi t0, t0, 4
  addi t1, t1, 4
  bltu t1, t2, 1b
  la   t0, _data_load
  la   t1, _data
2:lw   a0, 0(t0)
  lw   a1, 0(t1)
  bne  a0, a1, fail
  addi t0, t0, 4
  addi t1, t1, 4
  bltu t1, t2, 2b
  la   sp, stack_top
  la   t1, _data
  lw   a0, 8(t1)
  CHECK(a0, 0xCAFEBABE)

  // --- 2: words at both ends of the RAM and across a 1 KiB page boundary --------------------------
  TEST(2)
  li   t0, RAM + 0x3FFC
  li   t1, 0x0BADF00D
  li   t2, 0x600DCAFE
  sw   t1, 0(t0)
  sw   t2, 4(t0)
  li   t0, RAM + 0x7FFFFC
  li   a2, 0x55AA33CC
  sw   a2, 0(t0)
  li   t0, RAM
  li   a3, 0x12345678
  sw   a3, 0(t0)
  li   t0, RAM + 0x3FFC
  lw   a0, 0(t0)
  lw   a1, 4(t0)
  bne  a0, t1, fail
  bne  a1, t2, fail
  li   t0, RAM + 0x7FFFFC
  lw   a0, 0(t0)
  bne  a0, a2, fail
  li   t0, RAM
  lw   a0, 0(t0)
  bne  a0, a3, fail

  // --- 3: bytes and halves in every lane ---------------------------------------------------------
  TEST(3)
  la   t0, scratch
  li   t1, -1
  sw   t1, 0(t0)
  li   t1, 0x11
  sb   t1, 0(t0)
  li   t1, 0x22
  sb   t1, 1(t0)
  li   t1, 0x33
  sb   t1, 2(t0)
  li   t1, 0x84
  sb   t1, 3(t0)
  lw   a0, 0(t0)
  CHECK(a0, 0x84332211)
  li   t1, 0xA1B2
  sh   t1, 0(t0)
  lw   a0, 0(t0)
  CHECK(a0, 0x8433A1B2)
  li   t1, 0xC3D4
  sh   t1, 2(t0)
  lbu  a0, 0(t0)
  CHECK(a0, 0xB2)
  lbu  a0, 1(t0)
  CHECK(a0, 0xA1)
  lb   a0, 2(t0)
  CHECK(a0, 0xFFFFFFD4)
  lb   a0, 3(t0)
  CHECK(a0, 0xFFFFFFC3)
  lhu  a0, 0(t0)
  CHECK(a0, 0xA1B2)
  lh   a0, 2(t0)
  CHECK(a0, 0xFFFFC3D4)

  // --- 4: GPIO ------------------------------------------------------------------------------------
  TEST(4)
  li   t0, GPIO
  lw   a0, 4(t0)
  srli a1, a0, 8
  bnez a1, fail
  andi a0, a0, 0x3F
  sw   a0, 0(t0)
  lw   a1, 0(t0)
  bne  a0, a1, fail
  li   t1, 0x7F
  sw   t1, 4(t0)                  // the input word takes no write
  lw   a1, 0(t0)
  bne  a0, a1, fail

  // --- 5: timer registers ---------------------------------------------------------------------------
  TEST(5)
  li   t0, TIMER + 0xBFF8
  lw   a0, 0(t0)
  lw   a1, 0(t0)
  bgeu a0, a1, fail
  li   t0, TIMER + 0x4000
  li   t1, 0x00ABCDEF
  sw   t1, 4(t0)
  lw   a0, 4(t0)
  bne  a0, t1, fail

  // --- 6: error responses ---------------------------------------------------------------------------
  TEST(6)
  la   t0, constant
  EXPECT_TRAP(1f)
  sw   t1, 0(t0)                  // a write to the flash
  j    fail
1:CHECK(a5, 7)
  lw   a0, 0(t0)
  CHECK(a0, 0x01020304)
  li   t0, 0x01800000             // the second RAM is not mapped
  EXPECT_TRAP(1f)
  lw   a0, 0(t0)
  j    fail
1:CHECK(a5, 5)
  li   t0, 0x04000000
  EXPECT_TRAP(1f)
  sw   a0, 0(t0)
  j    fail
1:CHECK(a5, 7)
  li   t0, GPIO + 8
  EXPECT_TRAP(1f)
  lw   a0, 0(t0)
  j    fail
1:CHECK(a5, 5)

  // --- 7: no instruction is served from the RAM --------------------------------------------------
  TEST(7)
  la   t0, scratch
  li   t1, 0x00008067             // ret
  sw   t1, 0(t0)
  EXPECT_TRAP(1f)
  jalr ra, 0(t0)
  j    fail
1:CHECK(a5, 1)
  csrr a0, mtval
  bne  a0, t0, fail
  lw   a0, 0(t0)                  // the port still works after the refused fetch
  bne  a0, t1, fail

  // --- 8: calls with a stack in the RAM ------------------------------------------------------------
  TEST(8)
  li   a0, 6
  jal  ra, fib
  CHECK(a0, 8)

  // --- 9: a timer interrupt among loads and stores ------------------------------------------------
  TEST(9)
  li   t0, TIMER + 0xBFF8
  lw   a0, 0(t0)                  // the high word is 0 this early
  addi a0, a0, 1500
  li   t0, TIMER + 0x4000
  sw   a0, 0(t0)
  sw   x0, 4(t0)
  li   t1, 0x80
  csrw mie, t1
  csrsi mstatus, 8
  la   t0, scratch
  li   t1, 0
1:sw   t1, 0(t0)
  lw   a0, 0(t0)
  bne  a0, t1, fail
  sb   t1, 5(t0)
  lbu  a1, 5(t0)
  bne  a1, t1, fail
  addi t1, t1, 1
  beqz s0, 1b
  CHECK(s0, 1)

  // --- 10: the external interrupt ------------------------------------------------------------------
  TEST(10)
  li   t1, 0x800
  csrw mie, t1
  li   t0, GPIO
  li   t1, 0x2A
  sw   t1, 0(t0)
1:beqz s0, 1b                     // 1 from the timer interrupt
  li   t2, 2
2:bne  s0, t2, 2b
  csrw mie, x0

  // --- 11: sort eight words in the RAM ------------------------------------------------------------
  TEST(11)
  li   a3, 7
2:la   t1, unsorted
  mv   t2, a3
3:lw   a0, 0(t1)
  lw   a1, 4(t1)
  bgeu a1, a0, 4f
  sw   a1, 0(t1)
  sw   a0, 4(t1)
4:addi t1, t1, 4
  addi t2, t2, -1
  bnez t2, 3b
  addi a3, a3, -1
  bnez a3, 2b
  la   t0, sorted
  la   t1, unsorted
  li   t2, 8
5:lw   a0, 0(t0)
  lw   a1, 0(t1)
  bne  a0, a1, fail
  addi t0, t0, 4
  addi t1, t1, 4
  addi t2, t2, -1
  bnez t2, 5b

pass:
  li   tp, GPIO
  li   gp, 0xA5
  sw   gp, 0(tp)
1:j    1b
fail:
  li   tp, GPIO
  ori  gp, gp, 0xC0
  sw   gp, 0(tp)
1:j    1b

  .balign 4
handler:
  csrr tp, mcause
  bltz tp, 1f
  mv   a5, tp
  beqz s1, fail
  csrw mepc, s1
  li   s1, 0
  mret
1:addi s0, s0, 1
  andi tp, tp, 8                  // 11 external, 7 timer
  bnez tp, 2f
  li   tp, TIMER + 0x4000         // the next compare value is out of reach
  li   a4, -1
  sw   a4, 4(tp)
  mret
2:li   tp, GPIO
  li   a4, 0x40
  sw   a4, 0(tp)
  li   a4, 8                      // the request goes away and passes the synchroniser
3:addi a4, a4, -1
  bnez a4, 3b
  mret

fib:                              // fib(a0), recursive
  li   t0, 2
  bltu a0, t0, 1f
  addi sp, sp, -12
  sw   ra, 0(sp)
  sw   a0, 4(sp)
  addi a0, a0, -1
  jal  ra, fib
  sw   a0, 8(sp)
  lw   a0, 4(sp)
  addi a0, a0, -2
  jal  ra, fib
  lw   t0, 8(sp)
  add  a0, a0, t0
  lw   ra, 0(sp)
  addi sp, sp, 12
1:ret

  .section .rom, "a"
  .balign 4
constant:
  .word 0x01020304
sorted:
  .word 0x00000000, 0x00000005, 0x0000BEEF, 0x12345678, 0x7FFFFFFF, 0x80000000, 0xDEADBEEF, 0xFFFF0000

  .data
  .balign 4
  .word 0x55667788, 0xDEADBEEF, 0xCAFEBABE, 0x0F1E2D3C
unsorted:
  .word 0x00000005, 0xFFFF0000, 0x12345678, 0x80000000, 0x7FFFFFFF, 0x00000000, 0xDEADBEEF, 0x0000BEEF
  .bss
  .balign 4
scratch:
  .space 8
  .space 256
stack_top:
