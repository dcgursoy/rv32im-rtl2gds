// Start-up code of the compiled programs: registers, stack, trap vector, .bss, main, exit.
// The result of main goes to tohost: 1 for 0, else 2 * code + 1, as in the other tests.

  .section .vec0, "ax"
  la   t0, _start             // RESET_PC of TINY; never reached on FULL
  jr   t0

  .section .text.init, "ax"
  .globl _start
_start:
  // Every register is written before the first memory access (spec section 6).
  li x1, 0;  li x3, 0;  li x4, 0;  li x5, 0;  li x6, 0;  li x7, 0;  li x8, 0;  li x9, 0
  li x10, 0; li x11, 0; li x12, 0; li x13, 0; li x14, 0; li x15, 0
#ifndef __riscv_32e
  li x16, 0; li x17, 0; li x18, 0; li x19, 0; li x20, 0; li x21, 0; li x22, 0; li x23, 0
  li x24, 0; li x25, 0; li x26, 0; li x27, 0; li x28, 0; li x29, 0; li x30, 0; li x31, 0
#endif
  la   sp, __stack_top
  la   t0, trap
  csrw mtvec, t0
  la   t0, __bss_start
  la   t1, __bss_end
1:bgeu t0, t1, 2f
  sw   zero, 0(t0)
  addi t0, t0, 4
  j    1b
2:li   a0, 0
  li   a1, 0
  call main
#ifdef MAIN_RETURNS_NOTHING
  li   a0, 0                  // Dhrystone's main has no return statement; its results are compared
#endif
  .globl _exit
_exit:
  slli a0, a0, 1
  ori  a0, a0, 1
  la   t0, tohost
  sw   a0, 0(t0)
3:j    3b

  // No program here takes a trap on purpose.
  .balign 4
trap:
  csrr a0, mcause
  addi a0, a0, 0x700
  j    _exit

  .data
  .balign 16
  .globl tohost
tohost: .word 0
  .balign 16
