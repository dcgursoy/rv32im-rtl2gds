/* What a program sees of the FPGA system (fpga/rtl/rvp_fpga_sys.sv). */
#ifndef BOARD_H
#define BOARD_H

#define UART_DATA 0x10000000      /* store: send a byte; load: 1 while one is being sent */
#define LEDS      0x10000004
#define CLOCK_REG 0x10000008      /* clock frequency in Hz */

#define LED_RUN   1               /* start.S sets one of these: running, main gave 0, anything else */
#define LED_PASS  2
#define LED_FAIL  4

#ifndef __ASSEMBLER__
#include <stdint.h>
#define REG(a) (*(volatile uint32_t *)(a))

static inline void uart_byte(uint8_t c)
{
  while (REG(UART_DATA)) { }
  REG(UART_DATA) = c;
}

/* A terminal wants a carriage return with every line feed. */
static inline void uart_put(char c)
{
  if (c == '\n') uart_byte('\r');
  uart_byte((uint8_t)c);
}

/* For sw/bench/syscalls.c and the CoreMark port, which are built with this file in front. */
#define CONSOLE_PUT(c)   uart_put((char)(c))
#define STACK_RESERVE    0x1000
#define TICKS_PER_SECOND REG(CLOCK_REG)
#endif

#endif
