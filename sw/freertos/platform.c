/* Console, end of the run, and what the kernel calls when something is wrong. */
#include "FreeRTOS.h"
#include "task.h"
#include "platform.h"

void _exit(int code) __attribute__((noreturn));           /* the start-up code: sw/bench/crt0.S or fpga/sw/start.S */

void put_text(const char *s) { while (*s) CONSOLE_PUT(*s++); }

void put_number(uint32_t v)
{
  char d[10];
  int n = 0;
  do d[n++] = (char)('0' + v % 10); while (v /= 10);
  while (n) CONSOLE_PUT(d[--n]);
}

void use_kernel_traps(void)
{
  void freertos_risc_v_trap_handler(void);
  __asm__ volatile("csrw mtvec, %0" :: "r"(freertos_risc_v_trap_handler));
}

void finish(int code)
{
  portDISABLE_INTERRUPTS();
  _exit(code);
}

void assert_failed(const char *file, int line)
{
  portDISABLE_INTERRUPTS();
  put_text("assertion of the kernel, ");
  put_text(file);
  put_text(" line ");
  put_number((uint32_t)line);
  put_text(", FAILED\n");
  finish(1);
}

void vApplicationMallocFailedHook(void)
{
  portDISABLE_INTERRUPTS();
  put_text("out of heap, FAILED\n");
  finish(1);
}

void vApplicationStackOverflowHook(TaskHandle_t task, char *name)
{
  (void)task;
  portDISABLE_INTERRUPTS();
  put_text("stack overflow in ");
  put_text(name);
  put_text(", FAILED\n");
  finish(1);
}
