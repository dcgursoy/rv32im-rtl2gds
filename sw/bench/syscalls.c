/* What newlib and the benchmarks need from the system: a console, a heap, a clock, and for
   Dhrystone the number of runs, which that program asks for on its standard input. */
#include <stddef.h>
#include <stdint.h>

/* The FPGA build (fpga/sw/board.h) brings its own versions of these two. */
#ifndef CONSOLE_PUT
#define CONSOLE_PUT(c) (*(volatile uint8_t *)0x10000000 = (uint8_t)(c))
#endif
#ifndef STACK_RESERVE
#define STACK_RESERVE 0x10000
#endif
#ifndef STDIN_TEXT
#define STDIN_TEXT ""
#endif

extern char _end[], __stack_top[];
void _exit(int code);

/* The low half of mcycle: no timed section here is longer than 2^32 cycles. */
uint32_t cycles(void)
{
  uint32_t t;
  __asm__ volatile("csrr %0, mcycle" : "=r"(t));
  return t;
}

int _write(int fd, const char *buf, int len)
{
  (void)fd;
  for (int i = 0; i < len; i++) CONSOLE_PUT(buf[i]);
  return len;
}

int _read(int fd, char *buf, int len)
{
  static const char text[] = STDIN_TEXT;
  static unsigned pos;
  int n = 0;
  (void)fd;
  while (n < len && text[pos] != 0) buf[n++] = text[pos++];
  return n;
}

void *_sbrk(ptrdiff_t add)
{
  static char *brk = _end;
  char *old = brk;
  if (brk + add > __stack_top - STACK_RESERVE) return (void *)-1;
  brk += add;
  return old;
}

int _close(int fd) { (void)fd; return -1; }
int _fstat(int fd, void *st) { (void)fd; ((uint32_t *)st)[1] = 0020000; return 0; }   /* a character device */
int _isatty(int fd) { (void)fd; return 1; }
int _lseek(int fd, int off, int whence) { (void)fd; (void)off; (void)whence; return 0; }
int _kill(int pid, int sig) { (void)pid; _exit(sig); return 0; }
int _getpid(void) { return 1; }
