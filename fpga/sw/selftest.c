/* Self-test of the FPGA system, the first program for a new board. It tests what the core's own
   verification does not see: block RAM, address decode, serial port, clock, and a second start. The
   result comes over the serial line and on the LEDs; a failure names the number of the check. */
#include <stddef.h>
#include "board.h"

#define MTIME      0x0200BFF8u
#define MTIMECMP   0x02004000u
#define UNMAPPED   0x40000000u

extern char _image_end[], _data[], _end[], __stack_top[];

static volatile uint32_t trap_cause, trap_value, trap_resume;
static uint32_t failed;

void _exit(int) __attribute__((noreturn));                          /* start.S */

static void puts_raw(const char *s) { while (*s) uart_put(*s++); }

static void put_dec(uint32_t v)
{
  char d[10];
  int n = 0;
  do d[n++] = (char)('0' + v % 10); while (v /= 10);
  while (n) uart_put(d[--n]);
}

static void check(uint32_t number, int ok)
{
  if (ok) return;
  failed++;
  puts_raw("check ");
  put_dec(number);
  puts_raw(" FAILED\n");
}

static void __attribute__((interrupt("machine"), aligned(4))) on_trap(void)
{
  uint32_t cause, value;
  __asm__ volatile("csrr %0, mcause\n csrr %1, mtval" : "=r"(cause), "=r"(value));
  trap_cause = cause;
  trap_value = value;
  if (cause >> 31) REG(MTIMECMP + 4) = 0xFFFFFFFF;                  /* the timer: no further interrupt */
  else {
    /* Only an access that has to fail may come here, and it says where to go on. */
    uint32_t resume = trap_resume;
    trap_resume = 0;
    if (!resume) {
      puts_raw("unexpected trap, self-test FAILED\n");
      _exit(1);
    }
    __asm__ volatile("csrw mepc, %0" :: "r"(resume));
  }
}

/* One access that has to fail. The trap handler continues behind it. */
#define FAULT(insn, address)                                                                       \
  do {                                                                                             \
    trap_cause = trap_value = 0;                                                                   \
    __asm__ volatile("la t0, 1f\n sw t0, 0(%0)\n" insn "\n 1:" :: "r"(&trap_resume), "r"(address)  \
                     : "t0", "t1", "memory");                                                      \
  } while (0)
#define LOAD  "lw t1, 0(%1)"
#define STORE "sw t1, 0(%1)"
#define JUMP  "jalr t1, 0(%1)"

static int fault_ok(uint32_t cause, uint32_t value) { return trap_cause == cause && trap_value == value; }

/* Every 64th word of the free memory, in both parts of the RAM, holds its own address or the complement. */
static int memory_ok(uint32_t flip)
{
  const uint32_t from[2] = {((uint32_t)_image_end + 255) & ~255u, ((uint32_t)_end + 255) & ~255u};
  const uint32_t to[2] = {(uint32_t)_data, (uint32_t)__stack_top - 1024};
  int ok = 1;
  for (int part = 0; part < 2; part++)
    for (uint32_t p = from[part]; p < to[part]; p += 256) REG(p) = p ^ flip;
  for (int part = 0; part < 2; part++)
    for (uint32_t p = from[part]; p < to[part]; p += 256) ok &= REG(p) == (p ^ flip);
  return ok;
}

int main(void)
{
  static volatile uint32_t started = 0x5AFE1234;
  static volatile uint32_t word, empty;
  static uint32_t code[2];
  volatile uint32_t a, b;

  __asm__ volatile("csrw mtvec, %0" :: "r"(on_trap));
  puts_raw("\nrvp self-test, clock ");
  put_dec(REG(CLOCK_REG));
  puts_raw(" Hz\n");

  /* Initialised data and .bss are fresh, also after the reset button. */
  check(1, started == 0x5AFE1234 && empty == 0);
  started = 0;
  empty = 1;

  /* Byte lanes: another value into each byte and each half, the whole word read back every time. */
  uint32_t expect = 0x11223344;
  int stores = 1, loads = 1;
  word = expect;
  for (int i = 0; i < 4; i++) {
    uint32_t v = 0x91u + 0x1Bu * i;
    ((volatile uint8_t *)&word)[i] = (uint8_t)v;
    expect = (expect & ~(0xFFu << 8 * i)) | v << 8 * i;
    stores &= word == expect;
    loads &= ((volatile uint8_t *)&word)[i] == v && ((volatile int8_t *)&word)[i] == (int8_t)v;
  }
  for (int i = 0; i < 2; i++) {
    uint32_t v = 0xA5C3u + 0x1111u * i;
    ((volatile uint16_t *)&word)[i] = (uint16_t)v;
    expect = (expect & ~(0xFFFFu << 16 * i)) | v << 16 * i;
    stores &= word == expect;
    loads &= ((volatile uint16_t *)&word)[i] == v && ((volatile int16_t *)&word)[i] == (int16_t)v;
  }
  check(2, stores);
  check(3, loads);

  /* Address lines. */
  check(4, memory_ok(0));
  check(5, memory_ok(0xFFFFFFFF));

  /* Multiply and divide. */
  a = 123456789;
  b = 4567;
  check(6, a * b == 1186439587u && a / b == 27032 && a % b == 1645);
  a = 0x80000000;
  b = 0xFFFFFFFF;
  check(7, (int32_t)a / (int32_t)b == (int32_t)0x80000000 && (uint32_t)(((uint64_t)a * b) >> 32) == 0x7FFFFFFF);

  /* Code written by the program: addi a0, a0, n and ret. FENCE.I makes the new word visible. */
  for (uint32_t n = 1; n <= 2; n++) {
    code[0] = 0x00050513 | n << 20;
    code[1] = 0x00008067;
    __asm__ volatile("fence.i" ::: "memory");
    check(7 + n, ((uint32_t (*)(uint32_t))code)(40) == 40 + n);
  }

  /* Accesses with nothing behind them. */
  FAULT(LOAD, UNMAPPED);
  check(10, fault_ok(5, UNMAPPED));
  FAULT(STORE, UNMAPPED);
  check(11, fault_ok(7, UNMAPPED));
  FAULT(JUMP, UNMAPPED);
  check(12, fault_ok(1, UNMAPPED));
  FAULT(LOAD, __stack_top);
  check(13, fault_ok(5, (uint32_t)__stack_top));
  FAULT(JUMP, UART_DATA);
  check(14, fault_ok(1, UART_DATA));
  FAULT(LOAD, CLOCK_REG + 4);
  check(15, fault_ok(5, CLOCK_REG + 4));

  /* LEDs can be read back. */
  REG(LEDS) = 0xA;
  check(16, REG(LEDS) == 0xA);
  REG(LEDS) = LED_RUN;

  /* A timer interrupt, 500 cycles from now. */
  trap_cause = 0;
  REG(MTIMECMP + 4) = 0xFFFFFFFF;
  a = REG(MTIME);
  REG(MTIMECMP) = a + 500;
  REG(MTIMECMP + 4) = REG(MTIME + 4) + (a + 500 < a);
  __asm__ volatile("csrs mie, %0\n csrsi mstatus, 8" :: "r"(0x80));
  while (REG(MTIME) - a < 1000) { }
  __asm__ volatile("csrci mstatus, 8");
  check(17, trap_cause == 0x80000007);

  puts_raw(failed ? "self-test FAILED\n" : "self-test passed\n");
  return failed != 0;
}
