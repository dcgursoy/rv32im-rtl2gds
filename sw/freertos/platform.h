/* What the programs share: the console and the end of a run. The FPGA build puts fpga/sw/board.h in front,
   which brings its own console. */
#ifndef PLATFORM_H
#define PLATFORM_H
#include <stdint.h>

#ifndef CONSOLE_PUT
#define CONSOLE_PUT(c) (*(volatile uint8_t *)0x10000000 = (uint8_t)(c))
#endif
#define MSIP  (*(volatile uint32_t *)0x02000000)
#define MTIME (*(volatile uint32_t *)0x0200BFF8)          /* the low word */
#define MTIME_HIGH (*(volatile uint32_t *)0x0200BFFC)

void put_text(const char *s);
void put_number(uint32_t v);
void finish(int code) __attribute__((noreturn));          /* ends the run: 0 is a pass */
void use_kernel_traps(void);                              /* before the scheduler starts: the port leaves this to the program */

static inline uint32_t cycles(void)
{
  uint32_t t;
  __asm__ volatile("csrr %0, mcycle" : "=r"(t));
  return t;
}
#endif
