// Start-up code of the FPGA programs. Unlike sw/bench/crt0.S it copies the initialised data from the
// program image, so the reset button starts a program again as if the FPGA had just been configured.

#include "board.h"

  .section .text.init, "ax"
  .globl _start
_start:
  la   sp, __stack_top
  la   t0, trap
  csrw mtvec, t0
  li   t0, LEDS
  li   t1, LED_RUN
  sw   t1, 0(t0)

  la   t0, _data_load
  la   t1, _data
  la   t2, _data_end
1:bgeu t1, t2, 2f
  lw   t3, 0(t0)
  sw   t3, 0(t1)
  addi t0, t0, 4
  addi t1, t1, 4
  j    1b

2:la   t0, _bss
  la   t1, _bss_end
3:bgeu t0, t1, 4f
  sw   zero, 0(t0)
  addi t0, t0, 4
  j    3b

4:li   a0, 0
  li   a1, 0
  call main

  .globl _exit
_exit:
  li   t0, UART_DATA            // the last byte has left before the LED tells the end
1:lw   t1, 0(t0)
  bnez t1, 1b
  li   t1, LED_PASS
  beqz a0, 2f
  li   t1, LED_FAIL
2:sw   t1, LEDS - UART_DATA(t0)
3:j    3b

  .balign 4
trap:                           // a program that expects traps sets a handler of its own
  li   a0, 1
  j    _exit
