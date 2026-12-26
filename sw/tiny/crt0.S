// Start-up code of C programs on the TINY system: registers, stack, trap vector, .data copied from
// the flash, .bss, main. The result goes to the GPIO outputs: 0xA5 for 0, else 0xC0 + the low bits.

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
  la   t0, trap
  csrw mtvec, t0
  li   sp, 0x01800000           // the stack grows down from the end of the RAM
  la   t0, _data_load
  la   t1, _data
  la   t2, _data_end
1:bgeu t1, t2, 2f
  lw   a0, 0(t0)
  sw   a0, 0(t1)
  addi t0, t0, 4
  addi t1, t1, 4
  j    1b
2:la   t1, _bss
  la   t2, _bss_end
3:bgeu t1, t2, 4f
  sw   x0, 0(t1)
  addi t1, t1, 4
  j    3b
4:call main
report:
  andi a0, a0, 0x3F
  beqz a0, 5f
  ori  a0, a0, 0xC0
  j    6f
5:li   a0, 0xA5
6:li   t0, 0x03000000
  sw   a0, 0(t0)
7:j    7b

  .balign 4
trap:                           // no program here takes a trap on purpose
  li   a0, 0x3F
  j    report
